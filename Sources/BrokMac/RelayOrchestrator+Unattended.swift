import AppKit
import Combine
import CoreGraphics
import BrokKit

/// Work while nobody watches: reminders while Brok is closed, webhooks, and scheduled requests and
/// watches that run unattended.
extension RelayOrchestrator {
  // MARK: reminders while Brok is closed

  /// Where the reminders handed to macOS at quit are listed, so the next launch can take back
  /// the ones still pending and knows which already showed.
  private static let handoffFile = "relay/handoff.json"
  /// At quit: each plain reminder still to come becomes a scheduled macOS notification with the
  /// reminder's id. Only when notifications are allowed; nothing asks for permission at quit.
  /// Waits up to a second for macOS to take them.
  func handOffReminders(now: Date = Date()) {
    guard Self.persists, TaskNotifications.shared.supported else { return }
    // Stop Everything paused every reminder: macOS must not fire them while Brok is closed.

    let plan = ReminderHandoff.plan(reminders: reminders, now: now, paused: state.paused)
    guard !plan.isEmpty, TaskNotifications.shared.authorizedNow(timeout: 0.5) else {
      try? FileManager.default.removeItem(at: browser.library.root.appendingPathComponent(Self.handoffFile))
      return
    }
    persist(plan, Self.handoffFile)
    TaskNotifications.shared.schedule(plan, timeout: 1)
  }
  /// At launch: the handed-off notifications that have not fired go back to Brok's clock.
  func takeBackReminders(now: Date = Date()) {
    guard Self.persists else { return }
    let file = browser.library.root.appendingPathComponent(Self.handoffFile)
    guard let plan = browser.library.load([ReminderHandoff.Request].self, from: Self.handoffFile) else { return }
    try? FileManager.default.removeItem(at: file)
    shownWhileClosed = ReminderHandoff.delivered(plan, now: now)
    TaskNotifications.shared.withdraw(plan.map(\.id))
  }
  /// After reminder_create: the one line that says how this reminder behaves once Brok is
  /// closed, if anything needs the user. The request line and the allow-notifications line each
  /// show once per install; the notifications-off line shows while macOS has them off (F14).
  func noteReminderCreated(_ reminder: RelayReminder, now: Date = Date()) {
    let defaults = UserDefaults.standard
    if reminder.action {
      let kept = RelayOrchestrator.enabled || RelayOrchestrator.menuBar
      let key = "brok.assistant.requestNoticeShown"
      guard !kept, !defaults.bool(forKey: key) else { return }
      if Self.persists { defaults.set(true, forKey: key) }
      reminderNotice = .keepRunning(when: QuitGuard.when(reminder.due, now: now))
      return
    }
    switch TaskNotifications.shared.authorization {
    case .notDetermined:
      let key = "brok.assistant.notifyNoticeShown"
      guard !defaults.bool(forKey: key) else { return }
      if Self.persists { defaults.set(true, forKey: key) }
      reminderNotice = .allowNotifications
    case .denied: reminderNotice = .notificationsOff
    default: break
    }
  }
  /// “Keep Brok in the menu bar” from the request line.
  func keepInMenuBar() {
    if Self.persists { RelayOrchestrator.menuBar = true }
    RelayController.shared?.install()
    reminderNotice = .keptInMenuBar
  }

  // MARK: webhooks

  /// Relay's own folder in the library; the hook registry lives beside its state.
  var hookFolder: URL? { browser.library.root.appendingPathComponent("relay", isDirectory: true) }

  /// Hooks from Settings take deliveries while their switch is on. Owned links take them while
  /// one exists, since the person's own words made each (RelayLinks.swift); they need the work
  /// ledger, which opens here once.
  func runHookServer() {
    let legacy = RelayHookServer.enabled
    let owned = !desk.links.isEmpty
    guard legacy || owned, !RelayController.previewing,
      !CommandLine.arguments.contains("--verify")
    else {
      hookServer?.stop()
      hookServer = nil
      return
    }
    openWorkLedger()
    guard hookServer == nil else { return }
    guard let server = try? RelayHookServer(
      registry: hookRegistry, legacy: legacy, links: desk.links, ledger: desk.ledger, rates: desk.linkRates)
    else { return }
    server.start()
    hookServer = server
  }
  /// The hooks or the owned links changed: the receiver starts again with them, so a removed or
  /// paused one stops at once.
  func restartHookServer() {
    hookServer?.stop()
    hookServer = nil
    runHookServer()
  }

  /// Creates a hook; the secret it returns is shown once and never stored. Nil, and no hook,
  /// when the system could not make a random secret.
  @discardableResult
  func addHook(name: String) -> String? {
    guard let secret = RelayHookServer.newSecret() else { return nil }
    hookRegistry.append(RelayHookEntry(name: String(name.prefix(60)), secretDigest: RelayHookServer.digest(secret)))
    persistHooks()
    hookServer?.stop()
    hookServer = nil
    runHookServer()
    return secret
  }

  func removeHook(_ id: String) {
    hookRegistry.removeAll { $0.id == id }
    persistHooks()
    hookServer?.stop()
    hookServer = nil
    runHookServer()
  }

  private func persistHooks() {
    guard let data = try? JSONEncoder().encode(hookRegistry) else { return }
    try? data.write(to: hookFolder!.appendingPathComponent("hooks.json"), options: .atomic)
  }

  /// One webhook delivery: a turn that runs when Relay is idle, under the unattended
  /// protocol like every scheduled request, attributed in the ledger to the webhook.
  func enqueueWebhook(_ prompt: String) {
    guard !state.paused else { return }
    let turn = ScheduledTurn(reminder: RelayReminder(text: prompt, due: Date(), action: true), initiator: .webhook)
    note("A webhook fired", .auto)
    queueWork(turn, kind: .link, key: "hook:" + UUID().uuidString)
  }
  /// One Settings hook delivery already on disk (`RelayHook.enqueue`): its turn queues with its
  /// row, so it starts, ends and stops like every scheduled turn's. While Stop Everything holds it
  /// waits in the queue for Resume; with Relay off it is dropped, as before the ledger.
  func hookArrived(_ row: WorkLedger.Row) {
    guard Self.enabled else {
      moveWork(row.id, .drop, note: "Relay is off.")
      return
    }
    guard let run = QueuedRun.decoded(row.payload), !holds(row.id) else { return }
    note("A webhook fired", .auto)
    scheduledQueue.append(ScheduledTurn(reminder: run.reminder, initiator: run.initiator, ledgerID: row.id))
    drainScheduled()
  }

  /// One delivery of an owned link, already on disk in the work ledger (RelayWork.swift): its
  /// owner's unattended turn, queued like a webhook's with its row (`ledgerID`), reading
  /// `HookGate.Admitted.prompt` with the owner's scope in the owner's own chat (`drainScheduled`).
  /// A paused owner skips it (`dropped`, "Paused"); while Stop Everything holds, it is `missed`
  /// ("Stopped"); an owner that is gone drops it. The row starts, ends and stops like every
  /// scheduled turn's (`startWork`, `finishWork`, `stopEverything`).
  func enqueueLink(_ row: WorkLedger.Row) {
    guard let owner = team.profiles.first(where: { $0.id == row.owner }) else {
      moveWork(row.id, .drop, note: "Its assistant is gone.")
      return
    }
    if owner.isPaused {
      moveWork(row.id, .drop, note: "Paused")
      return
    }
    if state.paused {
      moveWork(row.id, .miss, note: "Stopped")
      return
    }
    guard !holds(row.id) else { return }
    // The link's id leads the row's key (`HookGate.Admitted.dedupeKey`: "<link id>:…").
    let link: String? = row.dedupeKey.split(separator: ":", maxSplits: 1).first.map(String.init)
    var queued = ScheduledTurn(
      reminder: RelayReminder(id: Self.linkTurnID(row.id), text: row.payload, due: row.due, action: true),
      initiator: .webhook, profileID: owner.id, ledgerID: row.id)
    queued.linkID = link
    scheduledQueue.append(queued)
    note("A link woke \(owner.name)", .auto)
    drainScheduled()
  }

  // MARK: scheduled requests and watches, unattended

  /// The life of an unanswered approval: reminded once after four hours, declined after a day.
  /// A step Relay asked for never waits forever. A deferred card (`deferAsk`) lives the same day,
  /// the life of the one-time yes it can give.
  func sweepApprovals(now: Date) {
    for approval in approvals {
      switch RelayApproval.duty(askedAt: approval.askedAt, remindedAt: approval.remindedAt, now: now) {
      case .remind:
        if let index = approvals.firstIndex(where: { $0.id == approval.id }) {
          approvals[index].remindedAt = now
        }
        TaskNotifications.shared.post(
          threadID: threadID, title: "Relay still needs you",
          body: approval.title, always: true, kind: .ask)
      case .decline:
        approvals.removeAll { $0.id == approval.id }
        ApprovalEnds.shared.end(approval.id, .expired)
        approval.answer(.no)
        note("An approval nobody answered was declined after a day: \(approval.title)", .auto)
      case .none: break
      }
    }
  }

  /// Starts the next queued turn when Brok is idle, in its owner's own Main chat with that
  /// assistant's engine and scope (SPEC I10); the person's own requests are Brok's, the main
  /// assistant's. A turn whose owner's chat is busy (a hand-off works there) waits for it, and the
  /// next one goes. Its ledger row moves to started before the turn goes, so after a crash it is
  /// missed, never run again (`recoverAfterLaunch`).
  func drainScheduled() {
    guard !working, !state.paused, activeScheduled == nil, !scheduledQueue.isEmpty else { return }
    guard let index = scheduledQueue.firstIndex(where: { ownerChatFree($0) }) else { return }
    let scheduled = scheduledQueue.remove(at: index)
    // A goal paused, ended or deleted after its check queued does not check; the next turn goes.
    let live = reminders.first { $0.id == scheduled.reminder.id }
    if scheduled.reminder.goal != nil, live?.goal == nil || live?.paused == true {
      dropWork(scheduled, note: "The goal was paused or ended before this check ran.")
      drainScheduled()
      return
    }
    let ownerID: String = scheduled.profileID ?? team.mainProfileID ?? team.activeID
    guard let owner = team.profiles.first(where: { $0.id == ownerID }) else {
      // Its assistant was deleted: nothing runs, and its failures pause the schedule.
      let why = "The assistant it belongs to was deleted."
      dropWork(scheduled, note: why)
      recordScheduleRun(scheduled.reminder, outcome: "failed", result: why)
      failScheduled(scheduled.reminder, detail: why)
      drainScheduled()
      return
    }
    // A paused assistant starts no turn (RelayProfile.paused): its queued turn is skipped.
    if owner.isPaused {
      dropWork(scheduled, note: "Paused")
      recordScheduleRun(scheduled.reminder, outcome: RelayReminder.skipped, result: "\(owner.name) is paused.")
      drainScheduled()
      return
    }
    // The briefing a fresh install starts with waits, like check-ins, until setup is done.
    if scheduled.reminder.id == RelayBriefing.reminderID, BrokChatSetup.shared.holdsCheckIns(self) {
      dropWork(scheduled, note: "Setup isn't finished")
      recordScheduleRun(scheduled.reminder, outcome: RelayReminder.skipped, result: "Setup isn't finished yet.")
      drainScheduled()
      return
    }
    let thread: String = owner.id == team.activeID ? threadID : mainThread(of: owner.id)
    // Its request in the step journal: the one it was queued again with, else a new one.
    let journal: String = scheduled.journal ?? UUID().uuidString
    activeScheduled = scheduled
    activeScheduled?.journal = journal
    turnSerial += 1
    if thread != threadID {
      ownerRun = OwnerRun(thread: thread, profileID: owner.id)
      ownerPersona = readState(RelayPersona.self, team.folder(owner.id) + "/persona.json") ?? RelayPersona()
    }
    // This turn's receipts, lines and plan card start empty in its chat (RelayAssistantTools.swift).
    desk.facts[thread] = nil
    desk.plans[thread] = nil
    scheduledRuleBlock = nil
    personTurn = false
    // An unattended turn reads what its request names: nothing it learns is the person's words.
    frames.begin(frameNow(thread: thread, readOutside: true))
    let serial = turnSerial
    sending = true
    cancelTurn = false
    var prompt: String
    if let live, let goal = live.goal {
      // The goal as it is now: the latest note and findings ride with the check.
      prompt = RelayGoal.prompt(text: live.text, goal: goal, now: RelayToolHost.stamp(Date()))
    } else {
      prompt = RelayUnattended.prompt(
        text: scheduled.reminder.text, repeats: scheduled.reminder.repeats, now: RelayToolHost.stamp(Date()),
        last: (live ?? scheduled.reminder).lastResult)
    }
    turnBrief = nil
    if scheduled.reminder.id == RelayBriefing.reminderID {
      let carry = PersonalCarry(agent: agent, into: thread)
      if let goals = RelayGoal.brief(briefGoals(now: Date(), carry: carry), now: Date()) { prompt += "\n" + goals }
      // The day's brief: the proactive loop neither briefs again today nor checks in right after.
      proactiveMemory.briefDay = RelayProactive.dayKey(Date())
      proactiveMemory.lastCheckIn = Date()
      persist(proactiveMemory, "relay/proactive.json")
      turnBrief = startBrief(prompt, carry: carry, in: thread)
      attachYesterday(to: thread)
    }
    // The owner thinks with its own engine (its route), in its own chat.
    restoreAfterLimit(owner.id)
    let engine = assistantEngine(owner)
    let target = AgentModel.DispatchTarget(
      mode: .anywhere, provider: engine.provider, model: engine.model, effort: engine.effort, actions: true,
      mac: true, relay: true, initiator: scheduled.initiator)
    let request = memoryRequest(for: scheduled)
    Task {
      // The row says started before the turn goes; one that another path moved first (Stop
      // Everything) does not run.
      let started = await startWork(scheduled)
      let current: Bool = activeScheduled?.reminder.id == scheduled.reminder.id
        && activeScheduled?.ledgerID == scheduled.ledgerID
      guard started, current else {
        frames.end(thread, serial: serial)
        sending = false
        cancelTurn = false
        if current { endScheduledHandover() }
        drainScheduled()
        return
      }
      await prepareMemory(request: request, thread: thread, profileID: owner.id)
      do {
        browser.stepJournal.nextTurn(in: thread, is: journal)
        defer { browser.stepJournal.settle(thread) }
        let id = try await agent.dispatch(prompt, into: thread, create: true, as: target)
        sending = false
        // Stop came while the turn was being handed over: it stops now that it started.
        if cancelTurn, let run = agent.hub.run(for: id) { agent.hub.stop(run) }
        cancelTurn = false
      } catch {
        frames.end(thread, serial: serial)
        sending = false
        cancelTurn = false
        endScheduledHandover()
        // The failure line belongs to the chat it ran in: a routine of another chat keeps its
        // reason in its run's record only, so "Send again" here never reruns something else.
        if thread == threadID { lastError = TurnFailure.couldNotAnswer(owner.name, reason: error.localizedDescription, app: engine.provider.name) }
        failWork(scheduled, note: String(error.localizedDescription.prefix(200)))
        if routineFailed(scheduled.reminder, run: nil, failure: error.localizedDescription, thread: thread) {
          drainScheduled()
          return
        }
        recordScheduleRun(
          scheduled.reminder, outcome: "failed", result: String(error.localizedDescription.prefix(200)), thread: thread)
        failScheduled(scheduled.reminder, detail: error.localizedDescription)
        drainScheduled()
      }
    }
  }
  /// What a scheduled turn's memory search reads (SPEC 4.7): a routine's own words. A link's
  /// turn reads the link's name and instruction only, never the delivery, which anyone who can
  /// call the link wrote; a delivery from a Settings hook searches with no words.
  private func memoryRequest(for scheduled: ScheduledTurn) -> String {
    guard scheduled.initiator == .webhook else { return scheduled.reminder.text }
    guard let id = scheduled.linkID, let link = desk.links.first(where: { $0.id == id }) else { return "" }
    return link.spec.name + " " + link.spec.instruction
  }
  /// A scheduled turn that did not start after all: nothing of it stays live.
  private func endScheduledHandover() {
    activeScheduled = nil
    ownerRun = nil
    ownerPersona = nil
    turnBrief = nil
    turnMemory = nil
    turnRules = nil
    turnCorrection = nil
  }
  /// Whether `turn`'s owner's chat can take it now. The active assistant's chat is free when
  /// Brok is (`working`); another one's while nothing runs or starts in it.
  private func ownerChatFree(_ turn: ScheduledTurn) -> Bool {
    let ownerID: String = turn.profileID ?? team.mainProfileID ?? team.activeID
    guard ownerID != team.activeID, team.profiles.contains(where: { $0.id == ownerID }) else { return true }
    guard let thread = knownMainThread(of: ownerID) else { return true }
    let busy: Bool = agent.hub.run(for: thread) != nil || handoffsStarting.contains(thread)
      || speakingElsewhere?.thread == thread
    return !busy
  }
  /// The end of a turn in another assistant's own chat (`ownerRun`): a scheduled turn, or the
  /// person's reply that went on after a switch. Its outcome lands as one in this chat does: the
  /// person's message is held at a usage limit or on a sign-in or connect card in that chat, then
  /// what waited for it goes.
  func endOwnerRun(_ run: AgentRun, needs: [ConnectNeed]) {
    // Its receipts, system lines and plan card land on its reply in that chat.
    landTurnFacts(run)
    // Its result is unread on its owner's row until that chat is opened.
    if let owner = ownerRun, Self.landsWords(run) { noteReplyLanded(profileID: owner.profileID, thread: owner.thread) }
    let scheduled = activeScheduled
    ownerRun = nil
    ownerPersona = nil
    turnMemory = nil
    turnRules = nil
    turnCorrection = nil
    turnBrief = nil
    activeScheduled = nil
    objectWillChange.send()
    var request: Held?
    if scheduled == nil, let kept = turnRequest, kept.thread == run.spec.threadID, run.spec.initiator == .relay {
      turnRequest = nil
      request = kept.held
    }
    let limited = holdLimited(run, request: request, scheduled: scheduled)
    if !limited, scheduled == nil { pressAnswered(run) }
    var carded = false
    if !limited, run.signedOut, let request, request.userMessage {
      showConnectCards(ConnectCards(threadID: run.spec.threadID, request: request, needs: [.aiApp(run.spec.provider)]))
      carded = true
    }
    if !limited, !carded, !needs.isEmpty, run.record.outcome != .stopped, let request, request.userMessage {
      showConnectCards(ConnectCards(threadID: run.spec.threadID, request: request, needs: needs))
      carded = true
    }
    if !limited, !carded, let request { Self.dropFiles(request) }
    if let scheduled {
      finishWork(scheduled, run: run, held: limited)
      if !limited { handleScheduled(scheduled.reminder, run: run) }
    }
    if !pending.isEmpty { sendPending() }
  }
}
