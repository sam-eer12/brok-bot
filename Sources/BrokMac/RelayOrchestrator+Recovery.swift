import AppKit
import Combine
import CoreGraphics
import BrokKit

/// When a turn cannot go on: the AI app's usage limit (hold, continue at reset, move elsewhere),
/// failures, Stop, rerun and Try again.
extension RelayOrchestrator {
  // MARK: the AI app's usage limit

  /// A turn the AI app's usage limit stopped (`AgentRun.usageLimit`, read from the app's own
  /// answer) is held in its chat rather than failed, by `UsageLimit.plan`: a message waits for the
  /// reset time (or for Continue now, when no time was named or it already went again); a
  /// scheduled run waits only when its schedule allows a run that late, else it is recorded as
  /// missed with why; a webhook, an alert and Brok's own turns fail as before. True when the
  /// turn was held or recorded as missed.
  func holdLimited(_ run: AgentRun, request: Held?, scheduled: ScheduledTurn?) -> Bool {
    guard run.record.outcome == .stuck, let limit = run.usageLimit else { return false }
    let app = run.spec.provider.name
    let origin: UsageLimit.Origin
    if let scheduled, scheduled.initiator == .scheduled {
      origin = .scheduled(due: scheduled.reminder.due, runLate: scheduled.reminder.runLate == true)
    } else if scheduled == nil, let request, request.userMessage {
      // Only the person's own message: a paired app's request is never held, since its pairing
      // is checked only when it arrives (the app sees the failed turn instead).
      origin = .message
    } else {
      origin = .unattended
    }
    let retried = scheduled?.retried ?? request?.retried ?? false
    // Only this chat's assistant moves; a scheduled run in another assistant's chat waits.
    let moves = scheduled == nil || run.spec.threadID == threadID
    var plan = UsageLimit.plan(origin, limit: limit, retried: retried, app: app, now: Date())
    if case .missed = plan, scheduled != nil, moves, !retried, !holdsCard(task: run.taskID), elsewhereStep()?.sameCost == true {
      plan = .hold(waits: false)
    }
    switch plan {
    case .fail:
      return false
    case .missed(let why):
      guard let scheduled else { return false }
      // Its history says why; the missed list offers Run now and Skip, with one notification.
      recordScheduleRun(scheduled.reminder, outcome: RelayReminder.missed, result: why, thread: run.spec.threadID)
      listMissed(scheduled.reminder, why: .usageLimit)
      return true
    case .hold(let waits):
      if let scheduled, held.contains(where: { $0.scheduled?.reminder.id == scheduled.reminder.id }) {
        recordScheduleRun(scheduled.reminder, outcome: RelayReminder.skipped,
                          result: "An earlier run is waiting for the usage limit.", thread: run.spec.threadID)
        return true
      }
      var item = request ?? Held(message: HeldMessage(text: "", at: Date(), reason: .usageLimit))
      // The id stays: sent again, it is the same request in the step journal.
      item.message = HeldMessage(
        id: item.message.id, text: scheduled?.reminder.text ?? item.message.text, at: Date(), reason: .usageLimit,
        threadID: run.spec.threadID, resetsAt: waits ? limit.resetsAt : nil)
      item.waits = waits
      item.retried = retried
      item.scheduled = scheduled
      held.append(item)
      noteLimited(run.spec.provider, until: limit.resetsAt)
      note("Held \(scheduled == nil ? "a message" : "scheduled request " + Self.short(scheduled?.reminder.text ?? "")) for \(app)'s usage limit", .auto)
      // The person's own message, or this chat's scheduled run, does not sit waiting: Brok
      // offers another AI app at once.
      if moves { continueElsewhere(item.id) }
      return true
    }
  }
  /// Messages that waited for a turn the limit stopped are held beside it, each with what it carried.
  func holdPending(_ limit: UsageLimit, app: String, thread: String) {
    for (index, text) in pending.enumerated() where pendingContext.indices.contains(index) {
      let context = pendingContext[index]
      // A paired app's request is never held; its waiting files go.
      guard context.userMessage,
        case .hold(let waits) = UsageLimit.plan(.message, limit: limit, retried: context.retried, app: app, now: Date())
      else {
        ComposerContext.discard(context.attachments.flatMap(\.filePaths), keeping: [])
        continue
      }
      held.append(Held(
        message: HeldMessage(text: text, at: Date(), reason: .usageLimit, threadID: thread, resetsAt: waits ? limit.resetsAt : nil),
        attachments: context.attachments, page: context.page, inWindow: context.inWindow, userMessage: context.userMessage,
        waits: waits, retried: context.retried))
    }
    pending = []
    pendingContext = []
  }
  /// The reset time came: each hold waiting for it goes once, as it was sent (its attachments,
  /// page and origin; a scheduled run queues again with its own). It gains nothing: the new turn
  /// mints its own capability and every step asks as usual. A hold whose chat is no longer
  /// Brok's chat on screen, one that comes while Stop Everything has Brok paused, and every
  /// hold in a preview wait for Continue now instead.
  func continueAtReset(now: Date = Date()) {
    for item in held where item.waits && (item.message.resetsAt.map { $0 <= now } ?? false) {
      guard !RunMode.previewing, !state.paused, item.scheduled != nil || item.message.threadID == threadID else {
        if let index = held.firstIndex(where: { $0.id == item.id }) { held[index].waits = false }
        continue
      }
      resend(item)
    }
    scheduleUsageTick(now: now)
  }
  /// Sends a usage-limit hold again, once: a message through `ask` with what it carried (marked
  /// `limitRetry`), a scheduled run queued again (`retried`). `byPerson`: Continue now or Use
  /// another AI app…; the reset time's own send waits for a running reply and, like any automatic
  /// retry, is not counted as a message written in the window. `unasked`: the send carries what
  /// a press carries, but nobody pressed (a move at the same cost that Brok made by itself), so
  /// it reads the journal as the reset time's send does. False when the hold stays.
  @discardableResult
  private func resend(_ item: Held, byPerson: Bool = false, unasked: Bool = false) -> Bool {
    // A step of it has an unknown outcome: a send nobody pressed does not go. It waits for
    // Continue now, where the step asks first (`StepJournal`).
    if !byPerson || unasked, case .waits = browser.stepJournal.resend(request: item.scheduled?.journal ?? item.id) {
      if let index = held.firstIndex(where: { $0.id == item.id }) { held[index].waits = false }
      return false
    }
    held.removeAll { $0.id == item.id }
    if let scheduled = item.scheduled {
      // The schedule as it is now: paused, deleted or out of runs meanwhile, it does not run.
      let live = reminders.first(where: { $0.id == scheduled.reminder.id })
        ?? (scheduled.reminder.repeats == .none ? scheduled.reminder : nil)
      guard let live, live.paused != true, !live.limitReached else {
        note("Scheduled request \(Self.short(scheduled.reminder.text)) was paused or removed while it waited for the usage limit", .auto)
        return true
      }
      queueWork(
        ScheduledTurn(
          reminder: live, initiator: scheduled.initiator, profileID: scheduled.profileID, retried: true,
          watchID: scheduled.watchID, journal: scheduled.journal),
        kind: scheduled.initiator == .webhook ? .link : .schedule, key: "retry:\(live.id):" + UUID().uuidString)
    } else {
      // Only the person's own press binds the tab again; the reset time's send, with nobody
      // there, goes without the page chip (a page chip with text keeps its text, not its tab).
      let attachments = byPerson ? item.attachments : item.attachments.map { chip -> BrokAttachment in
        var unbound = chip
        unbound.page = nil
        return unbound
      }
      ask(item.message.text, attachments: attachments, interrupt: byPerson, page: byPerson ? item.page : nil,
          inWindow: byPerson && item.inWindow, userMessage: item.userMessage, limitRetry: true, request: item.id)
    }
    return true
  }
  /// Continue now, on a usage-limit hold: it goes again once, now.
  func continueHeld(_ id: String) {
    guard let item = held.first(where: { $0.id == id }) else { return }
    resend(item, byPerson: true)
  }
  /// An AI app's usage limit is on until `until` (an hour when it named no time).
  func noteLimited(_ provider: Provider, until: Date?, now: Date = Date()) {
    limitedApps = limitedApps.filter { $0.value > now }
    limitedApps[provider.rawValue] = until ?? now.addingTimeInterval(Self.unnamedLimitWait)
    namedLimitResets[provider.rawValue] = until
  }
  /// Shared with `AppPeerHost` so team-tool limits and chat failover read one limit table.
  func notePeerLimit(_ provider: Provider, until: Date?, now: Date = Date()) {
    noteLimited(provider, until: until, now: now)
  }
  func limitedProviders(now: Date = Date()) -> Set<String> {
    Set(limitedApps.filter { $0.value > now }.keys).union(failedApps.filter { $0.value > now }.keys)
  }
  /// The AI app a usage-limit hold would move to now (`ModelFallback.elsewhere`): the person's
  /// backups from another AI app first, then any other installed, signed-in AI app that can
  /// answer as the assistant, never one whose own limit is still on.
  private func elsewhereStep(now: Date = Date()) -> ModelFallback.Step? {
    let engine = assistantEngine(team.active)
    guard let current = agent.routes(engine.provider, models: [engine.model]).first else { return nil }
    let canAnswer = { (provider: Provider) in provider != engine.provider && Self.assistantRouteRefusal(provider) == nil }
    let backups = ModelBackups.shared.entries.filter { canAnswer($0.provider) }
      .compactMap { agent.routes($0.provider, models: [$0.model]).first }
    let others = Provider.allCases.filter(canAnswer).compactMap { agent.routes($0, models: [""]).first }
    let limited = Set(limitedApps.filter { $0.value > now }.keys).union(failedApps.filter { $0.value > now }.keys)
    guard var step = ModelFallback.elsewhere(current: current, backups: backups, others: others, limited: limited) else { return nil }
    step.sameCost = step.sameCost || LimitFailover.allowed(from: current, to: step.route)
    return step
  }
  /// A usage-limit hold's next AI app: offered when the hold is made, on Use another AI app…,
  /// and again whenever an AI app connects (`releaseHeld`) if that brings a new one.
  func offerElsewhereAgain() {
    let fresh = elsewhereStep()?.route.id ?? ""
    for item in held where item.message.reason == .usageLimit && item.scheduled == nil
      && item.message.threadID == threadID && elsewhereOffered[item.id] != fresh {
      continueElsewhere(item.id)
    }
  }
  /// The person's `words` are the last thing they wrote here and nothing answered them yet: only
  /// Brok's own notices and its own prompts (a brief, a check-in) came after.
  nonisolated static func awaitsReply(_ words: String, in messages: [AgentMessage]) -> Bool {
    for message in messages.reversed() {
      let own = message.text.hasPrefix(RelayProactive.marker)
      if message.role == "you", !own { return message.text == words }
      if message.role != "you", message.notice != true, !message.text.isEmpty { return false }
    }
    return false
  }
  /// A message sent again after a usage limit (`Held.retried`) failed on the AI app it moved to
  /// (signed out, an expired sign-in, or any other error): that app is set aside for a while
  /// (`failedApps`), and when another AI app can answer, the message is held for the limit again
  /// and offered there at once. False when nothing else can answer, so the failure (or that
  /// app's sign-in card) shows as before.
  func moveOnAfterFailure(_ run: AgentRun, request: Held, now: Date = Date()) -> Bool {
    guard request.retried, request.userMessage, request.scheduled == nil else { return false }
    failedApps = failedApps.filter { $0.value > now }
    failedApps[run.spec.provider.rawValue] = now.addingTimeInterval(Self.failedAppWait)
    guard
      elsewhereStep(now: now) != nil || HarnessRegistry.shared.hasUnchecked
    else { return false }
    let reset = limitedApps.values.filter { $0 > now }.min()
    var item = request
    item.message = HeldMessage(text: request.message.text, at: now, reason: .usageLimit, threadID: run.spec.threadID,
                               resetsAt: reset)
    item.waits = reset != nil
    held.append(item)
    run.movedOn = true
    note("\(run.spec.provider.name) could not answer\(run.signedOut ? " (it needs a sign-in)" : ""); offered another AI app for the held message", .auto)
    continueElsewhere(item.id)
    return true
  }
  /// The assistant now thinks with an AI app whose limit is not on (a pick in the model list, or
  /// Use another AI app…): this chat's usage-limit holds go there at once, each once. The first
  /// goes as the person's own press; any after it waits for that reply. `byPerson` false: Brok
  /// made the move by itself, so a hold with a step whose outcome is unknown stays (`StepJournal`).
  func resumeLimitedHolds(on provider: String, byPerson: Bool = true, now: Date = Date()) {
    guard limitedApps[provider].map({ $0 <= now }) ?? true else { return }
    let waiting = held.filter { $0.message.reason == .usageLimit && $0.scheduled == nil && $0.message.threadID == threadID }
    var first = true
    for item in waiting {
      if resend(item, byPerson: first, unasked: !byPerson) { first = false }
    }
  }
  /// Use another AI app…, on a usage-limit hold (and at once when the hold is made): Brok moves
  /// to the next AI app that can answer (`elsewhereStep`), under the backup rules: a move at the
  /// same cost happens by itself, any other asks on its card first (`switchRoute`), and a move
  /// declines what its chat was asking. Once moved, the hold goes again once. With nothing that
  /// can answer, its row offers Connect, and connecting one offers it then. `byPerson`: the
  /// person pressed Use another AI app…. Without that press, a move at the same cost reads the
  /// step journal first: a hold with a step whose outcome is unknown does not move and does not
  /// go again by itself (`StepJournal`). Its row keeps Continue now and Use another AI app….
  func continueElsewhere(_ id: String, byPerson: Bool = false) {
    guard held.contains(where: { $0.id == id }) else { return }
    if let step = elsewhereStep() { return moveElsewhere(id, step, byPerson: byPerson) }
    elsewhereOffered[id] = ""
    // AI apps Brok has not checked yet (they are checked when first needed) cannot count as
    // ready: check them now, then look again.
    Task { [weak self] in
      await HarnessRegistry.shared.probeDeferredNow()
      guard let self, self.held.contains(where: { $0.id == id }), self.elsewhereOffered[id] == "",
        let step = self.elsewhereStep()
      else { return }
      self.moveElsewhere(id, step, byPerson: byPerson)
    }
  }
  private func moveElsewhere(_ id: String, _ step: ModelFallback.Step, byPerson: Bool) {
    elsewhereOffered[id] = step.route.id
    // The person's word: their press, or their answer on the card of a move that can cost.
    let asked = byPerson || !step.sameCost
    if !asked, let index = held.firstIndex(where: { $0.id == id }),
      case .waits = browser.stepJournal.resend(request: held[index].scheduled?.journal ?? id) {
      held[index].waits = false
      return
    }
    lastError = nil
    let assistant = team.activeID
    Task { [weak self] in
      guard let self, let item = await self.switchHeldRoute(id, step: step, assistant: assistant, byPerson: byPerson)
      else { return }
      self.resend(item, byPerson: true, unasked: !asked)
    }
  }
  /// At quit: a scheduled run waiting for the usage limit is not kept as a hold (only messages
  /// are). Its history says why, and it joins the missed list (relay/missed.json) without a
  /// notification, so the next launch offers Run now and Skip and runs nothing by itself.
  func missHeldRuns() {
    for item in held {
      guard let scheduled = item.scheduled else { continue }
      recordScheduleRun(scheduled.reminder, outcome: RelayReminder.missed,
                        result: "Brok quit before the usage limit reset.", thread: item.message.threadID)
      missedRuns = RelayMissedRun.adding(scheduled.reminder, why: .usageLimit, to: missedRuns)
    }
  }
  /// Takes a message waiting for the reply to finish (× on its chip).
  func removePending(at index: Int) {
    guard pending.indices.contains(index) else { return }
    pending.remove(at: index)
    if pendingContext.indices.contains(index) {
      // The message never goes: its waiting document files go now.
      ComposerContext.discard(pendingContext[index].attachments.flatMap(\.filePaths), keeping: [])
      pendingContext.remove(at: index)
    }
  }
  /// Edit, on a queued message: it leaves the queue for the box, with the chips that rode with
  /// it (their waiting files stay, since the message may still go).
  func takePending(at index: Int) -> (text: String, attachments: [BrokAttachment])? {
    guard pending.indices.contains(index) else { return nil }
    let text: String = pending.remove(at: index)
    let chips: [BrokAttachment] = pendingContext.indices.contains(index) ? pendingContext.remove(at: index).attachments : []
    return (text == BrokAttachment.noWords ? "" : text, chips)
  }
  /// Drops every message waiting for the reply, and their waiting document files with them.
  func dropPending() {
    ComposerContext.discard(pendingContext.flatMap(\.attachments).flatMap(\.filePaths), keeping: [])
    pending = []
    pendingContext = []
  }
  /// Tasks Brok started that are still working.
  var liveTasks: Int { childRuns.filter(\.isActive).count }
  /// Tasks you started yourself (not Brok, not its own chats) that are still working: a Stop
  /// never touches them, and its line says so.
  var otherLiveTasks: Int {
    agent.hub.runs.filter { run in
      let id = run.spec.threadID
      return run.isActive && !run.spec.relay && !isChild(id) && !knownThreadIDs.contains(id) && !agent.isBrokChatID(id)
    }.count
  }
  /// Stop (the composer's status line) and a bare “stop”: ends only Brok's reply. What waited
  /// for it goes, and only the approvals and questions its own turn asked are declined; the tasks
  /// it started, and their approvals, keep going. Then it says how many tasks still work.
  func stopReply() {
    cancelWelcome(suppress: true)
    frames.unbindPage(threadID)
    turnBrief = nil
    dropPending()
    redirecting = false
    if let run {
      agent.hub.stop(run)
    } else if sending {
      // The turn is still being handed to the AI app: it stops as soon as it starts.
      cancelTurn = true
    } else if let owner = ownerRun, let other = agent.hub.run(for: owner.thread) {
      // Another assistant's routine was what Brok was doing: it stops.
      agent.hub.stop(other)
    }
    // Only this turn's cards are declined (with one moved to an alert, and its steps waiting on
    // the one-time card); a task's stay up.
    declineApprovals(thread: threadID)
    // Questions come only from Brok's own tools (ask_user), so they are all this turn's.
    for form in questionForms { form.answer(nil) }
    questionForms = []
    stopNotice = .stoppedReply(working: liveTasks, others: otherLiveTasks)
    note("Stopped the reply", .user)
  }
  /// Declines every card one thread has open: its approvals, any that moved to an alert, and its
  /// steps waiting on the one-time card. Stop uses it for Brok's turn, a model switch for the
  /// chat it moves (AgentModel.switchModel), and Edit and rerun for the chat it rewinds
  /// (AgentModel.rewind), so no yes outlives the engine or the turns it was given to.
  func declineApprovals(thread: String) {
    // A person step's card stays: it waits on the person, not on the engine (R12).
    for approval in approvals where approval.threadID == thread && !approval.personStep { approval.answer(.no) }
    approvals.removeAll { $0.threadID == thread && !$0.personStep }
    MacApproval.declineAll(thread: thread)
    finishConsent(proceed: false, thread: thread)
  }
  /// Edit and rerun on one of the user's messages in Brok's chat: what waited for the reply
  /// goes, the chat is rewound to before the message (`AgentModel.rewind` stops the reply and
  /// declines its cards), and the new words go as a new message, so every step asks again.
  /// Not while the turn is still being handed to the AI app (`sending`): Edit hides then.
  /// The refusal when the words look like a key: nothing is rewound, and the caller says why.
  @discardableResult func rerun(_ messageID: String, text: String) -> String? {
    let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty, !sending, transcript.contains(where: { $0.id == messageID && $0.role == "you" })
    else { return nil }
    // Refused before the rewind: `ask` would refuse the same words only after the chat was cut.
    guard !ComposerGuard.looksLikeKey(prompt) else { return ComposerGuard.keyRefusal }
    let waiting = pending.count
    // Nothing here changes when the rewind is refused: the queued messages stay.
    guard let cleared = agent.rewind(messageID, in: threadID) else { return nil }
    frames.unbindPage(threadID)
    turnBrief = nil
    dropPending()
    redirecting = false
    for form in questionForms { form.answer(nil) }
    questionForms = []
    MessageEdit.announce(cleared: cleared + waiting)
    ask(prompt)
    return nil
  }

  func tryNumber(in thread: String) -> Int { turnTry?.thread == thread ? turnTry?.number ?? 1 : 1 }

  /// Try again: `again` sends the person's words once more, and the turn it starts is the next try.
  func retrying(_ again: () -> Void) {
    let next: Int = tryNumber(in: threadID) + 1
    let before: Int = turnSerial
    tryingAgain = true
    again()
    tryingAgain = false
    // Only a turn that started counts: held or refused words are no new try.
    if turnSerial != before { turnTry = (thread: threadID, number: next) }
  }
  /// Try again on a burst that got no answer: its messages go again together, each its own bubble.
  func retryBurst() {
    let burst: [AgentMessage] = AgentMessage.burst(before: transcript.count, in: transcript)
    guard !sending, !working, let first = burst.first, agent.rewind(first.id, in: threadID) != nil else { return }
    turnBrief = nil
    dropPending()
    redirecting = false
    pending = burst.map(\.text)
    pendingContext = burst.map { _ in
      (attachments: [], trail: nil, page: nil, inWindow: true, userMessage: true, retried: false, request: nil)
    }
    sendPending()
  }
  /// “Stop them too” after a Stop: every task Brok started stops; Brok is not paused.
  func stopTasks() {
    for run in childRuns where run.isActive { agent.hub.stop(run) }
    stopNotice = nil
  }
}
