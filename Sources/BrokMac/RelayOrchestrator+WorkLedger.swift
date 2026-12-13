import AppKit
import Combine
import CoreGraphics
import BrokKit

/// The work ledger (relay/work.sqlite): opening and restoring it; queueing, starting, finishing and
/// failing scheduled work; goal ends; schedule costs and weekly limits; and missed runs.
extension RelayOrchestrator {
  // MARK: the work ledger

  /// Opens the work ledger once, off the main thread, and runs its launch recovery before any
  /// scheduled turn: a run that had started becomes missed (nobody knows what it did, so it never
  /// runs again by itself) and joins the missed list, where the person skips it or starts a new
  /// run. Runs still queued come back to the queue; one that waited past its grace is listed as
  /// missed instead. UI previews open no ledger.
  func openWork() {
    guard !RunMode.previewing else {
      workReady = true
      return
    }
    let url = browser.library.root.appendingPathComponent(Self.workFile)
    workOpening = Task { [weak self] in
      let opened = await Task.detached(priority: .utility) {
        () -> (ledger: OffMain<WorkLedger>, queued: [WorkLedger.Row], missed: [WorkLedger.Row])? in
        guard let ledger = try? WorkLedger(url: url) else { return nil }
        // Before any run: every started row becomes missed, and nothing runs it again.
        _ = try? ledger.recoverAfterLaunch()
        _ = try? ledger.prune()
        let queued: [WorkLedger.Row] = (try? ledger.queued(limit: WorkLedger.maxRows)) ?? []
        let missed: [WorkLedger.Row] = (try? ledger.missed(limit: WorkLedger.maxRows)) ?? []
        return (ledger: OffMain(ledger, label: "brok.relay.work"), queued: queued, missed: missed)
      }.value
      guard let self else { return }
      self.workReady = true
      guard let opened else {
        self.note("I could not open my list of queued work, so a quit or a crash may lose a scheduled run.", .auto)
        return
      }
      self.work = opened.ledger
      // The one ledger instance: the link receiver writes its rows there too (RelayWork.swift).
      self.desk.ledger = opened.ledger.store
      self.restoreWork(queued: opened.queued, missed: opened.missed)
      // The receiver starts again with the ledger, so a delivery is on disk before its 200.
      if !self.desk.links.isEmpty || self.hookServer != nil { self.restartHookServer() }
      self.drainScheduled()
    }
  }
  /// The rows the last launch left. A missed one joins the missed list once (Run now or Skip) and
  /// leaves the ledger's own list; a queued one queues again, or, when it waited past its grace,
  /// is missed and listed the same way. A row this build cannot read is dropped.
  private func restoreWork(queued: [WorkLedger.Row], missed: [WorkLedger.Row]) {
    guard let work else { return }
    var cleared: [Int64] = []
    var late: [Int64] = []
    var unreadable: [Int64] = []
    var unanswered: [Int64] = []
    var lostLinks = 0
    for row in missed {
      if let run = QueuedRun.decoded(row.payload) {
        listMissed(run.reminder, why: .interrupted)
      } else if row.kind == .link {
        lostLinks += 1
      }
      cleared.append(row.id)
    }
    if lostLinks > 0 {
      note("\(lostLinks) link deliver\(lostLinks == 1 ? "y" : "ies") stopped when Brok closed. Brok did not run \(lostLinks == 1 ? "it" : "them") again.", .auto)
    }
    let now = Date()
    for row in queued {
      guard let run = QueuedRun.decoded(row.payload) else {
        // An owned link's row holds the delivery's prompt, not a queued run (RelayHookServer).
        if row.kind == .link {
          enqueueLink(row)
        } else if row.kind == .proposal {
          // A deferred card comes back while its one-time yes could still live, and still needs
          // Allow; past its day it closes, and the step never runs without a new card.
          if let ask = RelayDeferred.restored(row.payload, now: now) {
            restoreDeferred(ask, key: row.dedupeKey)
          } else {
            unanswered.append(row.id)
          }
        } else {
          unreadable.append(row.id)
        }
        continue
      }
      if RelayMissedRun.isMissed(run.reminder, now: now) {
        listMissed(run.reminder, why: .asleep)
        late.append(row.id)
        continue
      }
      guard !holds(row.id) else { continue }
      scheduledQueue.append(restoredTurn(run, ledgerID: row.id))
    }
    let clear = cleared
    let miss = late
    let drop = unreadable
    let closed = unanswered
    work.post { ledger in
      for id in closed { _ = try ledger.move(id, .drop, note: "Nobody answered its card within a day.") }
      for id in miss { _ = try ledger.move(id, .miss, note: "It waited past its time while Brok was closed.") }
      for id in drop { _ = try ledger.move(id, .drop, note: "This build cannot read it.") }
      for id in clear + miss { _ = try ledger.clearMissed(id) }
    }
  }
  /// A queued turn from the ledger, with the kept sign-ins its live schedule still names. A
  /// one-time copy keeps none: a Sign out since the quit could not reach it.
  private func restoredTurn(_ run: QueuedRun, ledgerID: Int64) -> ScheduledTurn {
    var reminder = run.reminder
    reminder.signInSites = reminders.first { $0.id == reminder.id }?.signInSites
    return ScheduledTurn(
      reminder: reminder, initiator: run.initiator, profileID: run.profileID, retried: run.retried == true,
      ledgerID: ledgerID)
  }
  /// The ledger row `id` is the running or a queued turn already.
  func holds(_ id: Int64) -> Bool {
    activeScheduled?.ledgerID == id || scheduledQueue.contains { $0.ledgerID == id }
  }
  /// Queues one turn Brok runs by itself: its ledger row first (what makes it survive a quit or
  /// a crash; `key` makes a repeat write nothing), then the queue; it starts when Brok is idle.
  func queueWork(_ turn: ScheduledTurn, kind: WorkLedger.Kind, key: String) {
    let id = turn.reminder.id
    let epoch = workEpoch
    writing.append(id)
    Task { [weak self] in
      guard let self else { return }
      let queued = await self.writeWork([(turn: turn, kind: kind, key: key)])
      if let index = self.writing.firstIndex(of: id) { self.writing.remove(at: index) }
      self.enqueue(queued, epoch: epoch)
    }
  }
  /// Turns whose rows were written join the queue, unless Stop Everything came while they were
  /// written: then their rows are dropped.
  func enqueue(_ queued: [ScheduledTurn], epoch: Int) {
    guard epoch == workEpoch, !state.paused else {
      for turn in queued { dropWork(turn, note: "Stop Everything removed it before it ran.") }
      return
    }
    scheduledQueue.append(contentsOf: queued)
    drainScheduled()
  }
  /// Writes each turn's row (`WorkLedger.enqueue`, off the main thread). Returns the turns to
  /// queue, each with its row: a key the ledger already holds in another state is left out (it
  /// ran, or it was missed, and never runs twice), and so is one that waits there already. With no
  /// ledger, or when it cannot write, the turns queue in memory only, as before the ledger.
  func writeWork(_ items: [(turn: ScheduledTurn, kind: WorkLedger.Kind, key: String)]) async -> [ScheduledTurn] {
    if !workReady { await workOpening?.value }
    guard let work else { return items.map(\.turn) }
    var entries: [(kind: WorkLedger.Kind, owner: String, key: String, payload: String, due: Date)?] = []
    for item in items {
      let run = QueuedRun(
        reminder: item.turn.reminder, initiator: item.turn.initiator, profileID: item.turn.profileID,
        retried: item.turn.retried)
      let entry: (kind: WorkLedger.Kind, owner: String, key: String, payload: String, due: Date)? = run.payload().map {
        (kind: item.kind, owner: run.owner, key: item.key, payload: $0, due: item.turn.reminder.due)
      }
      entries.append(entry)
    }
    let rows = entries
    let written: [WorkLedger.Row?]? = try? await work.run { (ledger: WorkLedger) -> [WorkLedger.Row?] in
      var out: [WorkLedger.Row?] = []
      for entry in rows {
        guard let entry else {
          out.append(nil)
          continue
        }
        let result = try ledger.enqueue(
          entry.kind, owner: entry.owner, dedupeKey: entry.key, payload: entry.payload, due: entry.due)
        out.append(result.row)
      }
      return out
    }
    guard let written else { return items.map(\.turn) }
    var out: [ScheduledTurn] = []
    for (index, item) in items.enumerated() {
      // Too long to write: it runs from memory, as before the ledger.
      guard index < written.count, let row = written[index] else {
        out.append(item.turn)
        continue
      }
      guard row.state == .queued, !holds(row.id) else { continue }
      var turn = item.turn
      turn.ledgerID = row.id
      out.append(turn)
    }
    return out
  }
  /// The row goes to started before its turn. False when another path moved it first, or when the
  /// ledger could not write it: a run whose start is not written down does not go.
  func startWork(_ turn: ScheduledTurn) async -> Bool {
    guard let id = turn.ledgerID, let work else { return true }
    let moved: Bool? = try? await work.run { (ledger: WorkLedger) -> Bool in try ledger.move(id, .start) }
    guard let moved else {
      recordScheduleRun(turn.reminder, outcome: "failed", result: "I could not write down that it started, so it did not run.")
      return false
    }
    return moved
  }
  /// The row of a turn that ended: finished, or failed with why (the usage limit holds it).
  func finishWork(_ turn: ScheduledTurn, run: AgentRun, held: Bool) {
    guard let id = turn.ledgerID, let work else { return }
    let resumes = run.record.outcome == .stopped && interruptedWork == id
    if interruptedWork == id { interruptedWork = nil }
    let done: Bool = run.record.outcome == .done && !held
    let transition: WorkLedger.Transition = done ? .finish : .fail
    let outcome = run.record.outcome.rawValue.replacingOccurrences(of: "_", with: " ")
    let note: String? = held ? "It waits for the AI app's usage limit."
      : resumes ? "You interrupted it. It runs again after your turn."
      : done ? nil : run.stepLimit.map(StepBudget.line) ?? "It ended: " + outcome
    work.post { ledger in _ = try ledger.move(id, transition, note: note) }
    if resumes { resumeLater(turn, row: id) }
  }
  /// Queues a turn the person interrupted once more (`WorkLedger.resumeKey`): it runs after
  /// their turn. A re-run that is interrupted again does not come back.
  private func resumeLater(_ turn: ScheduledTurn, row id: Int64) {
    guard let work else { return }
    let epoch = workEpoch
    Task { [weak self] in
      let key: String? = try? await work.run { (ledger: WorkLedger) -> String? in
        guard let row = try ledger.row(id: id), row.kind == .schedule else { return nil }
        return WorkLedger.resumeKey(row.dedupeKey)
      }
      guard let self, let resumeKey = key, epoch == self.workEpoch, !self.state.paused else { return }
      // A step of it has an unknown outcome: it does not run again by itself (`StepJournal`).
      if let journal = turn.journal, case .waits = self.browser.stepJournal.resend(request: journal) {
        self.note("An interrupted request was not run again. Brok cannot tell whether one of its steps finished", .auto)
        return
      }
      var again = turn
      again.ledgerID = nil
      self.queueWork(again, kind: .schedule, key: resumeKey)
    }
  }
  /// The row of a queued turn that will not run.
  func dropWork(_ turn: ScheduledTurn, note: String) {
    guard let id = turn.ledgerID, let work else { return }
    work.post { ledger in _ = try ledger.move(id, .drop, note: note) }
  }
  /// The row of a turn that stopped: failed when it had started, else dropped.
  func failWork(_ turn: ScheduledTurn, note: String) {
    guard let id = turn.ledgerID, let work else { return }
    work.post { ledger in
      let failed = try ledger.move(id, .fail, note: note)
      if !failed { _ = try ledger.move(id, .drop, note: note) }
    }
  }
  /// What came of one scheduled request: the reply decides whether the user hears anything;
  /// failures accumulate toward the pause. Every run lands in the schedule's history.
  func handleScheduled(_ reminder: RelayReminder, run: AgentRun) {
    // A site rule that refused a step: it replaces a failure or an empty result, never a goal
    // check's findings or a question for the person.
    let ruleSite = scheduledRuleBlock
    scheduledRuleBlock = nil
    // Its step budget ran out: the schedule's history and the Board say so, in the budget's line.
    if let limit = run.stepLimit {
      recordScheduleRun(reminder, outcome: "stopped", result: StepBudget.line(limit), thread: run.spec.threadID,
                        tokens: run.record.tokens)
      return
    }
    if run.record.outcome == .stopped {
      note("Cancelled scheduled request “\(String(reminder.text.prefix(60)))”", .user)
      return
    }
    let reply = run.reportedSummary
      ?? run.transcript.last(where: { $0.role == "assistant" && !$0.text.isEmpty })?.text ?? ""
    let thread = run.spec.threadID
    guard run.record.outcome == .done else {
      if let site = ruleSite {
        recordRuleBlock(reminder, site: site, thread: thread, tokens: run.record.tokens)
        return
      }
      if routineFailed(reminder, run: run, failure: reply, thread: thread) { return }
      recordScheduleRun(reminder, outcome: "failed", result: String(reply.prefix(200)), thread: thread, tokens: run.record.tokens)
      failScheduled(reminder, detail: reply.isEmpty ? "The run could not finish." : String(reply.prefix(200)))
      return
    }
    // A goal's check reports only what is new; a question for the user goes the usual way.
    if reminder.goal != nil, RelayMarks.after(RelayUnattended.inputMark, in: reply) == nil {
      goalChecked(reminder, reply: reply, thread: thread, tokens: run.record.tokens)
      return
    }
    switch RelayUnattended.interpret(reply: reply, failed: false) {
    case .quiet where ruleSite != nil, .report where ruleSite != nil:
      recordRuleBlock(reminder, site: ruleSite ?? "", thread: thread, tokens: run.record.tokens)
    case .quiet:
      recordScheduleRun(reminder, outcome: "nothing new", result: nil, thread: thread, tokens: run.record.tokens)
      note("Scheduled request “\(String(reminder.text.prefix(60)))”: nothing new", .auto)
    case .needsInput(let question):
      recordScheduleRun(reminder, outcome: "needs you", result: String(question.prefix(200)), thread: thread, tokens: run.record.tokens)
      dueReminders.append(reminder)
      // The notification opens the chat the run answered in: its owner's (SPEC I10). It holds
      // names only (SPEC I14): the question stays in the chat.
      let name = notificationName(thread: thread)
      TaskNotifications.shared.post(threadID: thread, title: name, body: "Needs you", always: true, kind: .ask)
      showPanel()
    case .report(let text):
      recordScheduleRun(reminder, outcome: "done", result: String(text.prefix(200)), thread: thread, tokens: run.record.tokens)
      // The report can hold words from mail, pages or another app: they stay in the chat.
      let name = notificationName(thread: thread)
      TaskNotifications.shared.post(threadID: thread, title: name, body: Self.updateBody(name), always: true)
    }
  }
  /// The name a notification about `thread` shows: the assistant whose chat it is, else Brok.
  func notificationName(thread: String) -> String {
    assistantOwning(thread: thread).map { profileName($0) } ?? RelayTeam.mainName
  }
  /// A notification body that holds a name only (SPEC 2.12, I14): "Scout has an update."
  static func updateBody(_ name: String) -> String { "\(name) has an update." }
  /// A check-in's notification: a name and how many ideas wait in Activity, never their words
  /// (SPEC I14): "Brok has 2 ideas."
  static func ideasBody(_ name: String, count: Int) -> String {
    count == 0 ? updateBody(name) : "\(name) has \(count == 1 ? "an idea" : "\(count) ideas")."
  }
  /// What came of one goal check: only findings never reported before reach the person, as a
  /// notification and on the goal's card; the note carries to the next check; a met goal or a run
  /// of quiet checks ends it, and it says why.
  private func goalChecked(_ reminder: RelayReminder, reply: String, thread: String, tokens: Int?) {
    guard let live = reminders.first(where: { $0.id == reminder.id }), let goal = live.goal else { return }
    // Pause or Done during the hand-over stopped nothing; the reply lands in the history only.
    guard live.paused != true else {
      recordScheduleRun(live, outcome: RelayReminder.skipped, result: "Paused while the check started.", thread: thread, tokens: tokens)
      return
    }
    let check = goal.read(reply, at: Date())
    let found = check.findings
    recordScheduleRun(
      live, outcome: found.isEmpty ? "nothing new" : "done",
      result: found.first.map { "\(found.count) new: " + String($0.text.prefix(160)) }, thread: thread, tokens: tokens)
    // The run limit may have paused it just now; the check lands on the schedule as it is.
    let counted = reminders.first { $0.id == reminder.id } ?? live
    let next = counted.checked(check)
    updateReminders { list in
      if let index = list.firstIndex(where: { $0.id == reminder.id }) { list[index] = next }
    }
    if !found.isEmpty {
      note("Goal \(Self.short(live.text)): \(found.count) new", .auto)
      // A finding is page text: the notification holds a name only, and the finding stays on
      // the goal's card (SPEC I14).
      let name = notificationName(thread: thread)
      TaskNotifications.shared.post(threadID: thread, title: name, body: Self.updateBody(name), always: true)
    } else {
      note("Goal \(Self.short(live.text)): nothing new", .auto)
    }
    if next.goalEnded, !counted.goalEnded { announceGoalEnd(next) }
  }
  /// Goals past their end date end and say why; the clock does this before anything runs.
  func endDueGoals(now: Date) {
    let ending = reminders.compactMap { $0.endingIfDue(now: now) }
    guard !ending.isEmpty else { return }
    updateReminders { list in
      for goal in ending {
        if let index = list.firstIndex(where: { $0.id == goal.id }) { list[index] = goal }
      }
    }
    for goal in ending { announceGoalEnd(goal) }
  }
  private func announceGoalEnd(_ goal: RelayReminder) {
    let why = goal.goal?.ended ?? ""
    note("Goal \(Self.short(goal.text)) ended: \(why)", .auto)
    TaskNotifications.shared.post(
      threadID: threadID, title: "Goal ended", body: "\(Self.short(goal.text)): \(why)", always: true)
  }
  /// Done on a goal's card: it ends now and keeps its findings; a check queued or running stops.
  func endGoal(_ reminder: RelayReminder) {
    changeReminder(reminder.id, "Ended goal \(Self.short(reminder.text))") { $0 = $0?.ending("You marked it done") }
    stopChecks(reminder.id)
  }
  /// A goal's Pause and Done take effect at once: its queued check goes and a running one stops.
  private func stopChecks(_ id: String) {
    for turn in scheduledQueue where turn.reminder.id == id { dropWork(turn, note: "It was paused or ended before it ran.") }
    scheduledQueue.removeAll { $0.reminder.id == id }
    guard activeScheduled?.reminder.id == id else { return }
    if let run { agent.hub.stop(run) }
    if let owner = ownerRun, let other = agent.hub.run(for: owner.thread) { agent.hub.stop(other) }
  }
  /// One run in the schedule's history (the last ten). A run that ran counts toward the run
  /// limit, and the run that uses it up pauses the schedule and says so; a skipped one only lands
  /// in the history.
  func recordScheduleRun(
    _ reminder: RelayReminder, outcome: String, result: String?, thread: String? = nil, tokens: Int? = nil
  ) {
    var stopped: RelayReminder?
    var overspent: RelayReminder?
    let now = Date()
    updateReminders {
      guard let i = $0.firstIndex(where: { $0.id == reminder.id }) else { return }
      let run = RelayReminder.Run(outcome: outcome, result: result, thread: thread, tokens: tokens)
      $0[i].history = Array((($0[i].history ?? []) + [run]).suffix(10))
      if outcome != RelayReminder.skipped, outcome != RelayReminder.missed {
        // A run that came back clears the failure streak; a failed one is counted by failScheduled.
        if outcome != "failed" {
          $0[i].failures = nil
          $0[i].lastResult = result
        }
        if $0[i].limit != nil {
          $0[i].runs = ($0[i].runs ?? 0) + 1
          if $0[i].limitReached, $0[i].paused != true {
            $0[i].paused = true
            stopped = $0[i]
          }
        }
      }
      // Its tokens count toward its week whatever came of the run, after the run limit: a run that
      // uses up both reads as the run limit.
      let counted = $0[i].counting(tokens: tokens ?? 0, now: now)
      $0[i] = counted.reminder
      if counted.paused { overspent = counted.reminder }
    }
    if let stopped, let limit = stopped.limit {
      note("Scheduled request \(Self.short(stopped.text)) stopped after \(limit) run\(limit == 1 ? "" : "s")", .auto)
    }
    if let overspent { announceCostPause(overspent, now: now) }
  }
  /// A schedule its weekly token limit paused: a line in Brok's chat and one notification, with
  /// the week's count and the day it runs again. Every other schedule keeps running.
  private func announceCostPause(_ reminder: RelayReminder, now: Date) {
    let used = UsageLedger.Summary.short(reminder.tokensThisWeek(now: now))
    let limit = reminder.weeklyTokens.map(UsageLedger.Summary.short) ?? ""
    let again = RelayReminder.nextWeek(after: now).formatted(.dateTime.weekday(.wide))
    note("Paused \(Self.short(reminder.text)) until \(again): it used \(used) of its \(limit) tokens this week", .auto)
    // Counts only (SPEC I14): the schedule's words stay in the chat line and in Automations.
    TaskNotifications.shared.post(
      threadID: threadID, title: "Brok paused a schedule until \(again)",
      body: "It used \(used) tokens this week, over its limit of \(limit). Your other schedules keep running. Turn it back on in Automations.",
      always: true)
  }
  /// Weekly token limits, each tick: a schedule its limit paused runs again once a new week began,
  /// and one already over its limit (the limit lowered, an undo) pauses before it runs again.
  func checkWeeklyLimits(now: Date) {
    let lifted = reminders.compactMap { $0.liftingCostPause(now: now) }
    let over = reminders.filter { $0.action && $0.paused != true && $0.overWeeklyLimit(now: now) }
    guard !lifted.isEmpty || !over.isEmpty else { return }
    updateReminders { list in
      for reminder in lifted {
        if let i = list.firstIndex(where: { $0.id == reminder.id }) { list[i] = reminder }
      }
      for reminder in over {
        if let i = list.firstIndex(where: { $0.id == reminder.id }) { list[i] = list[i].pausingForCost() }
      }
    }
    for reminder in lifted where reminder.paused != true {
      note("\(Self.short(reminder.text)) runs again: a new week began", .auto)
    }
    for reminder in over { announceCostPause(reminder, now: now) }
  }
  /// The tokens of the turn an alert's change started, on the run that recorded the change.
  func countWatchTurn(_ id: String, tokens: Int?) {
    guard let tokens, tokens > 0 else { return }
    updateWatches { list in
      guard let i = list.firstIndex(where: { $0.id == id }), let runs = list[i].history,
        let last = runs.lastIndex(where: { $0.outcome == "changed" })
      else { return }
      list[i].history?[last].tokens = tokens
    }
  }
  /// This schedule's run is going now or waits in the queue.
  func isBusy(_ id: String) -> Bool {
    activeScheduled?.reminder.id == id || scheduledQueue.contains { $0.reminder.id == id }
      || held.contains { $0.scheduled?.reminder.id == id } || writing.contains(id)
  }
  /// Run now: one run of a scheduled request, queued exactly like a timed one, so it runs under
  /// the same unattended rules (`runsUnattended`: no Autopilot, every step judged as scheduled).
  /// The click gives it no more freedom. Its next time stays; the run counts toward the limit.
  /// False when it cannot run now (stopped, the limit reached, a paused goal); a run skipped
  /// because the last one is still going counts as handled.
  @discardableResult func runNow(_ reminder: RelayReminder) -> Bool {
    guard !state.paused, let current = reminders.first(where: { $0.id == reminder.id }), current.action,
      !current.limitReached, current.goal == nil || current.paused != true
    else { return false }
    if current.skipsWhileBusy, isBusy(current.id) {
      recordScheduleRun(current, outcome: RelayReminder.skipped, result: "The last run was still going.")
      return true
    }
    note("Running scheduled request \(Self.short(current.text)) now", .user)
    queueWork(
      ScheduledTurn(reminder: current, initiator: .scheduled, profileID: current.profileID), kind: .schedule,
      key: "now:\(current.id):" + UUID().uuidString)
    return true
  }
  /// A request that did not run at its time (the Mac asleep, Brok closed or stopped, or the AI
  /// app's usage limit): listed in Brok's chat with one notification, once per schedule
  /// (RelayMissedRun.adding). The caller decides it was missed; nothing here runs it.
  func listMissed(_ reminder: RelayReminder, why: RelayMissedRun.Why) {
    let listed = RelayMissedRun.adding(reminder, why: why, to: missedRuns)
    guard listed != missedRuns else { return }
    missedRuns = listed
    let missed = RelayMissedRun(reminder: reminder, why: why)
    note(missed.line, .auto)
    TaskNotifications.shared.post(threadID: threadID, title: missed.title, body: missed.name, always: true)
  }
  /// The missed card's Run now is off: Brok is stopped, or the schedule used up its run limit.
  func missedBlocked(_ missed: RelayMissedRun) -> Bool {
    state.paused || reminders.first { $0.id == missed.id }?.limitReached == true
  }
  /// Run now on a missed run: the same run Run now in Settings starts, under the same unattended
  /// rules and cards. The card goes only once the run is under way. A one-time request has left
  /// the list, so its copy queues the same way.
  func runMissed(_ missed: RelayMissedRun) {
    guard !state.paused else { return }
    if reminders.contains(where: { $0.id == missed.id }) {
      if runNow(missed.reminder) { missedRuns.removeAll { $0.id == missed.id } }
      return
    }
    missedRuns.removeAll { $0.id == missed.id }
    // A repeating schedule that is no longer listed was deleted meanwhile: nothing runs.
    guard missed.reminder.action, missed.reminder.repeats == .none else { return }
    note("Running scheduled request \(Self.short(missed.reminder.text)) now", .user)
    queueWork(
      ScheduledTurn(reminder: missed.reminder, initiator: .scheduled, profileID: missed.reminder.profileID),
      kind: .schedule, key: "now:\(missed.reminder.id):" + UUID().uuidString)
  }
  /// Skip: the missed run is dropped; the schedule's history says so and its next run stays.
  func skipMissed(_ missed: RelayMissedRun) {
    missedRuns.removeAll { $0.id == missed.id }
    recordScheduleRun(missed.reminder, outcome: RelayReminder.skipped, result: missed.title + ".")
  }
  func pauseSchedule(_ reminder: RelayReminder) {
    changeReminder(reminder.id, "Paused \(Self.short(reminder.text))") { $0 = $0?.pausing() }
    if reminder.goal != nil { stopChecks(reminder.id) }
  }
  func failScheduled(_ reminder: RelayReminder, detail: String) {
    let failures = (reminder.failures ?? 0) + 1
    let pause = RelayUnattended.shouldPause(failures: failures)
    updateReminders {
      if let i = $0.firstIndex(where: { $0.id == reminder.id }) {
        $0[i].failures = failures
        $0[i].lastResult = String(detail.prefix(200))
        if pause { $0[i].paused = true }
      }
    }
    note("Scheduled request “\(String(reminder.text.prefix(60)))” failed (\(failures))", .auto)
    if pause {
      TaskNotifications.shared.post(
        threadID: threadID, title: "Brok paused a schedule",
        body: "“\(String(reminder.text.prefix(80)))” failed \(failures) times and is paused. Resume it in Settings › Assistants.",
        always: true)
      showPanel()
    }
  }
  /// The user resumed a schedule they, the failure limit, the run limit or an update paused.
  func resumeSchedule(_ reminder: RelayReminder) {
    let now = Date()
    changeReminder(reminder.id, "Resumed \(Self.short(reminder.text))") { $0 = $0?.resumed(now: now) }
  }
  /// A routine card's switch (`Receipt.item` holds the schedule's id): the person's own press
  /// pauses or turns on that schedule, as Settings does, with no model turn and no typed words, so
  /// no stored text ever counts as the person's message. Turning on keeps `ScheduleGuard`'s count.
  func setRoutineOn(id: String, on: Bool) {
    guard !TodoBoard.isReminder(id), let reminder = reminders.first(where: { $0.id == id }) else { return }
    let paused: Bool = reminder.paused == true
    if !on {
      if !paused { pauseSchedule(reminder) }
      return
    }
    guard paused else { return }
    let others: Int = ScheduleRequest.actionRoutinesOn(reminders, except: id)
    if let refusal = ScheduleRequest.refusal(
      repeats: reminder.repeats, cron: reminder.cron, acts: reminder.action, actionRoutinesOn: others)
    {
      lastError = refusal.words
      return
    }
    resumeSchedule(reminder)
  }
}
