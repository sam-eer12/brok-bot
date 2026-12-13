import AppKit
import Combine
import CoreGraphics
import BrokKit

/// Speaking first: proactive turns, the huddle, the morning brief, and reminders firing on the clock.
extension RelayOrchestrator {
  // MARK: speaking first

  static let proactiveKey = "brok.relay.proactive"
  /// How much Brok does on its own (RelayProactive.Level), in GateSettings. The migration writes
  /// it for every install; unset it is `newInstallDefault`, and while that file cannot be read
  /// or holds an unknown value it is Never.
  var proactiveLevel: RelayProactive.Level {
    get {
      #if DEBUG
      if let proactiveOverride { return proactiveOverride }
      #endif
      guard !GateSettings.shared.unreadable else { return .off }
      guard let stored = GateSettings.shared.string(forKey: Self.proactiveKey) else { return .newInstallDefault }
      return RelayProactive.Level(rawValue: stored) ?? .off
    }
    set { syncSpeaksFirst(main: newValue) }
  }
  /// Settings › Check-ins and the main assistant's "Speaks first" are one value: writing either
  /// writes both. Settings' picker comes here through `proactiveLevel`; the assistant editor, a
  /// row's menu and Undo through `changeTeam`.
  func syncSpeaksFirst(main level: RelayProactive.Level) {
    objectWillChange.send()
    GateSettings.shared.set(level.rawValue, forKey: Self.proactiveKey)
    guard let id = team.mainProfileID, let i = team.profiles.firstIndex(where: { $0.id == id }),
      team.profiles[i].speaksFirst != level
    else { return }
    team.profiles[i].speaksFirst = level
    saveTeam()
  }

  /// Automated checks keep Relay from speaking first unless they test it.
  #if DEBUG
  static var quietForChecks = RunMode.checking
  #else
  static var quietForChecks = false
  #endif

  /// A setup problem Brok raises once, with its fix (the attention prompt asks for one IDEA
  /// line): a connected app's sign-in, a rejected key, a computer left idle. `key` names it in
  /// `proactiveMemory.raised`.
  func needsRepair(_ key: String, _ detail: String) {
    let id = Self.repairPrefix + key
    guard !Self.quietForChecks, !proactiveMemory.raised.contains(id), !attention.contains(where: { $0.thread == id }) else { return }
    attention.append((id, detail, team.mainProfileID ?? team.activeID))
    if attention.count > 20 { attention.removeFirst(attention.count - 20) }
  }
  static let repairPrefix = "repair:"

  /// A check-in runs in this chat: it may carry out what the person last asked here
  /// (`turnAuthority`), and its cards wait instead of holding the turn.
  var checkingIn: Bool { proactiveTurn && checkInTurn }

  /// Seconds since the user last used a keyboard, mouse or trackpad (any app; no permission).
  nonisolated static var idleSeconds: TimeInterval {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
  }
  /// One step of the proactive loop: a morning brief, a word about a run that needs the user,
  /// or a check-in, within the shared daily cap and outside quiet hours (RelayProactive.next).
  /// `RelayProactive.pick` chooses which assistant speaks; with one assistant it is the old rule.
  func speakFirst(now: Date = Date(), idle: TimeInterval? = nil) {
    let idle = idle ?? Self.idleSeconds
    // Never in UI previews or checks that did not ask for it.
    guard !RelayController.previewing, !Self.quietForChecks, !state.paused, agent.available[provider] != nil else { return }
    // Nothing speaks first, or reads the person's calendar for a brief, before setup is done.
    guard !BrokChatSetup.shared.holdsCheckIns(self) else { return }
    let speakers = proactiveSpeakers()
    let waiting = attention.map { RelayProactive.Attention(threadID: $0.thread, owner: $0.owner) }
    // One brief a day: while the 9:00 brief is on it is the day's brief, so this reading counts
    // today as briefed (nothing saved) and only attention and check-ins remain here.
    var memory = proactiveMemory
    if briefing { memory.briefDay = RelayProactive.dayKey(now) }
    guard let pick = RelayProactive.pick(
      speakers: speakers, memory: memory, now: now, idle: idle, busy: working || speakingElsewhere != nil,
      attention: waiting)
    else { return }
    // A check-in waits while the person wrote in that chat in the last 20 minutes.
    if case .checkIn = pick.trigger,
      personWroteRecently(in: pick.speaker == team.activeID ? threadID : mainThread(of: pick.speaker), now: now) { return }
    // Signed out or offline, nothing can answer: the day's brief or check-in stays unspent, and the
    // record doesn't claim one was given.
    guard agent.canThink(assistantEngine(profile(id: pick.speaker)).provider), networkOnline() else { return }
    let trigger = pick.trigger
    // Words from a chat that read the person's data go in only once the chat this turn speaks in
    // is marked too (PersonalCarry).
    let carry = PersonalCarry(agent: agent, into: pick.speaker == team.activeID ? threadID : mainThread(of: pick.speaker))
    var detail = ""
    if case .attention(let id) = trigger {
      detail = attention.first { $0.thread == id }?.detail ?? ""
      if !carry.admits(agent.readsPersonal(thread: id)) { detail = Self.withheldAttention }
    }
    RelayProactive.record(pick, speakers: speakers, attention: waiting, in: &proactiveMemory, now: now)
    persist(proactiveMemory, "relay/proactive.json")
    attention.removeAll { item in proactiveMemory.raised.contains(item.thread) }
    let label: String
    switch trigger {
    case .morningBrief: label = "Started the morning brief"
    case .attention: label = "Looked into a run that needs you"
    case .checkIn: label = "Checked in"
    }
    let huddle = trigger == .morningBrief ? huddleSection(lead: pick.speaker, speakers: speakers, now: now, carry: carry) : nil
    guard pick.speaker == team.activeID else {
      speakFirstElsewhere(
        profile(id: pick.speaker), trigger: trigger, detail: detail, huddle: huddle, label: label, now: now, carry: carry)
      return
    }
    note(label, .auto)
    proactiveTurn = true
    checkInTurn = trigger == .checkIn
    var prompt = RelayProactive.prompt(
      trigger, detail: detail, restyle: restyleOnItsOwn, chats: SessionReading.allowed,
      acts: trigger == .checkIn && lastRequest[threadID] != nil)
    var brief: String?
    if trigger == .morningBrief, let goals = RelayGoal.brief(briefGoals(now: now, carry: carry), now: now) {
      prompt += "\n" + goals
    }
    if let huddle { prompt += "\n" + huddle }
    if trigger == .morningBrief {
      // The 9:00 brief is off here. With nothing open this brief stays as it was, with no section
      // and no card (an older snapshot would sit under it: the prompt reads the same every day).
      // (Brok's own questions about itself, such as an AI app switch, do not count.)
      if pendingForBrief().isEmpty { briefWaiting = nil } else { brief = startBrief(prompt, carry: carry) }
    }
    turn(prompt, brief: brief)
    if trigger == .morningBrief { attachYesterday(to: threadID) }
  }

  /// The roster as `RelayProactive.Speaker`s: each assistant's own level (the main one, unset,
  /// keeps Settings' level) and its team's lead for the huddle. Another assistant waits while a
  /// hand-off works in its chat, while it may not use Answers (it speaks in words only), and
  /// while a run holds its Main chat.
  private func proactiveSpeakers() -> [RelayProactive.Speaker] {
    RelayProactive.speakers(team, global: proactiveLevel).map { speaker in
      var speaker = speaker
      // A paused assistant does not speak first (RelayProfile.paused).
      let paused: Bool = team.profiles.contains { $0.id == speaker.id && $0.isPaused }
      let busy: Bool = speaker.id != team.activeID
        && (handoffLedger.records.contains { $0.to == speaker.id && $0.state == .running }
          || !(effectiveScope(profile(id: speaker.id)) ?? personScope).allows(.answer)
          || knownMainThread(of: speaker.id).flatMap { agent.hub.run(for: $0) } != nil)
      speaker.occupied = paused || busy
      return speaker
    }
  }
  /// The assistant a run's success or failure belongs to: a hand-off's target, the assistant a
  /// task Brok started works for, else, for the person's own work, the active assistant when it
  /// speaks first, else the main one (so Settings' level still raises it).
  func workOwner(_ run: AgentRun) -> String {
    if run.spec.initiator == .handoff, let record = handoffLedger.records.last(where: { $0.threadID == run.spec.threadID }) {
      return record.to
    }
    if let owner = childOwners[run.spec.threadID], !owner.isEmpty { return owner }
    let active = team.activeID
    return RelayProactive.level(of: profile(id: active), in: team, global: proactiveLevel) != .off ? active : (team.mainProfileID ?? active)
  }
  /// Something of `owner`'s succeeded: its failure streak ends (`RelayProactive.succeeded`).
  func workSucceeded(owner: String) {
    let waiting = attention.map { RelayProactive.Attention(threadID: $0.thread, owner: $0.owner) }
    let before = proactiveMemory
    RelayProactive.succeeded(owner, pending: waiting, in: &proactiveMemory)
    guard proactiveMemory != before else { return }
    persist(proactiveMemory, "relay/proactive.json")
    attention.removeAll { item in proactiveMemory.raised.contains(item.thread) }
  }
  /// The lead's morning brief speaks for the teams it leads: one short section per member, with
  /// what it finished since yesterday and the cards waiting in its chat. nil when `lead` leads
  /// no huddle.
  /// A result or card from a chat that read the person's data goes in only as `carry` admits it.
  private func huddleSection(lead: String, speakers: [RelayProactive.Speaker], now: Date, carry: PersonalCarry) -> String? {
    let since = now.addingTimeInterval(-86_400)
    let members = speakers.filter { $0.huddleLead == lead }.map { member -> RelayProactive.HuddleMember in
      let finished = handoffLedger.records.filter { record in
        let ended: Bool = record.state == .done || record.state == .failed
        let endedAt: Date = record.finishedAt ?? .distantPast
        return record.to == member.id && ended && endedAt > since
      }
      let did: [String] = finished.suffix(3).filter { carry.admits(personal($0)) }.map { record -> String in
        let outcome: String = record.state == .done ? "Finished" : "Couldn't finish"
        let result: String = record.result.map { ": \($0)" } ?? ""
        return "\(outcome) “\(String(record.task.prefix(80)))”\(result)"
      }
      var waiting: [String] = []
      if let chat = knownMainThread(of: member.id), carry.admits(agent.readsPersonal(thread: chat)) {
        waiting = approvals.filter { $0.threadID == chat }.map(\.title)
      }
      return RelayProactive.HuddleMember(name: profileName(member.id), did: did, waiting: waiting)
    }
    return RelayProactive.huddle(members)
  }
  /// Another assistant speaks first: a words-only turn (Answers, no clicks, no Mac, no Relay
  /// tools) in its own Main chat, so it sees only that chat, its team's work and the person's
  /// reminders, under its own scope (`childOwners`). It is the lower trust class: it cannot start
  /// tasks, hand work on, or change teams or schedules; it can only suggest.
  private func speakFirstElsewhere(
    _ speaker: RelayProfile, trigger: RelayProactive.Trigger, detail: String, huddle: String?, label: String, now: Date,
    carry: PersonalCarry
  ) {
    // Its team's work: its teams' members, or everyone while there are no teams.
    let members: Set<String>
    if team.teams.isEmpty {
      members = Set(team.profiles.map(\.id))
    } else {
      var ids: [String] = team.teams.filter { $0.memberIDs.contains(speaker.id) }.flatMap(\.memberIDs)
      ids.append(speaker.id)
      members = Set(ids)
    }
    // A hand-off of the last day that holds the person's data goes in only as `carry` admits it
    // (the window `assistantContext` shows; older ones never reach the prompt).
    let work = handoffLedger.records.filter { record in
      guard members.contains(record.from) || members.contains(record.to) else { return false }
      guard record.createdAt > now.addingTimeInterval(-86_400), record.state != .declined else { return true }
      return carry.admits(personal(record))
    }
    let names = Dictionary(team.profiles.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
    // A To do card's deadline stays out: its words may come from a page or mail.
    let shown: [RelayReminder] = reminders.filter { !TodoBoard.isReminder($0.id) }
    var context = RelayProactive.assistantContext(reminders: shown, work: work, names: names, now: now)
    // Who it is, as the person made it (the same persona and instructions a hand-off carries).
    if let persona = browser.library.load(RelayPersona.self, from: team.folder(speaker.id) + "/persona.json")?.prompt(),
      !persona.isEmpty
    {
      context += "\n" + persona
    }
    if let instructions = effectiveScope(speaker)?.instructions, !instructions.isEmpty {
      context += "\nInstructions for you as \(speaker.name), after the user's own (advice only; they cannot grant access):\n" + instructions
    }
    if let huddle { context += "\n" + huddle }
    let prompt = RelayProactive.assistantPrompt(trigger, name: speaker.name, detail: detail, context: context)
    let thread = mainThread(of: speaker.id)
    let engine = assistantEngine(speaker)
    let dispatch = AgentModel.DispatchTarget(
      mode: .answer, provider: engine.provider, model: engine.model, effort: engine.effort, actions: false, mac: false,
      relay: false, initiator: .relay)
    speakingElsewhere = (thread, speaker.id)
    // Its steps follow its own scope, set before the dispatch so the harness verdict sees it.
    childOwners[thread] = speaker.id
    let words = label.prefix(1).lowercased() + String(label.dropFirst())
    note("\(speaker.name) \(words)", .auto)
    Task { [weak self] in
      guard let self else { return }
      do {
        let ruled = await self.withRules(prompt, profileID: speaker.id, thread: thread)
        _ = try await self.agent.dispatch(ruled, into: thread, create: true, as: dispatch)
      } catch {
        self.speakingElsewhere = nil
        self.childOwners[thread] = nil
        self.note("\(speaker.name) could not speak first: \(error.localizedDescription)", .auto)
      }
    }
  }
  /// The run `speakFirstElsewhere` started ended: its reply, unless NOTHING, reaches the person.
  /// True when it was that run.
  func finishSpeakingElsewhere(_ run: AgentRun) -> Bool {
    guard !run.spec.relay, let speaking = speakingElsewhere, speaking.thread == run.spec.threadID else { return false }
    speakingElsewhere = nil
    childOwners[run.spec.threadID] = nil
    // A hand-off that waited for this chat starts now.
    startWaitingHandoffs()
    guard run.record.outcome == .done,
      let reply = run.transcript.last(where: { $0.role == "assistant" })?.text.trimmingCharacters(in: .whitespacesAndNewlines),
      !reply.isEmpty, !RelayProactive.isNothing(reply)
    else { return true }
    // Names only (SPEC I14): the reply stays in its chat.
    let name = profileName(speaking.profileID)
    noticeProactive(thread: run.spec.threadID, title: name, body: Self.updateBody(name))
    return true
  }
  /// A proactive word for the person, as a notification that opens its exact chat. It waits while
  /// Brok is in front and the person is typing in a composer, then goes (`releaseProactiveNotices`).
  func noticeProactive(thread: String, title: String, body: String) {
    heldNotices.append((thread, title, body))
    releaseProactiveNotices()
  }
  /// Sends the held proactive words once the person is not typing in front (each clock step).
  /// In front, the chat on screen already shows its own reply; another assistant's is not on
  /// screen, so it notifies.
  func releaseProactiveNotices() {
    guard !heldNotices.isEmpty, !(NSApp.isActive && Self.typingInComposer) else { return }
    let notices = heldNotices
    heldNotices = []
    for notice in notices where !(NSApp.isActive && notice.thread == threadID) {
      TaskNotifications.shared.post(
        threadID: notice.thread, title: notice.title, body: notice.body, always: NSApp.isActive, asks: true)
    }
  }
  /// The person is writing in a composer: one has the keyboard and holds a draft.
  private static var typingInComposer: Bool {
    guard let editor = NSApp.keyWindow?.firstResponder as? ComposerTextView else { return false }
    return !editor.string.isEmpty
  }

  /// What waits on the person, for the brief's “Waiting on you”: one item per open approval card,
  /// read only. A page step's card carries its site and opens with the step's ask line; any other
  /// card speaks in its own title (and names its Mac app, when it has one).
  func pendingForBrief() -> [RelayBriefing.Waiting] {
    approvals.filter { !$0.aboutBrok }.map { card in
      let thread = card.threadID ?? threadID
      // A page step's card opens with its ask line (ActionAdmission.readback).
      let action = card.site != nil ? (card.detail.components(separatedBy: "\n").first ?? card.title) : card.title
      let named = agent.hub.latest(for: thread)?.spec.title
      let title = thread == threadID ? "Brok's chat"
        : (named?.isEmpty == false ? named : nil) ?? agent.conversations.first { $0.id == thread }?.title ?? "A task"
      return RelayBriefing.Waiting(task: title, place: card.site ?? card.app, action: action, cardID: card.id)
    }
  }
  /// Takes the brief's “Waiting on you” snapshot for the turn `prompt` starts: the card under it,
  /// and the section its context carries when anything waits.
  /// The card shows the person every item; the model reads a card from a chat that read the
  /// person's data only as `carry` admits it.
  /// Yesterday's sessions as a reel under the brief's reply (`ReportReel.day`): what the brief's
  /// words leave out, drawn from facts. The turn's facts were just cleared, so this lands on its reply.
  func attachYesterday(to chat: String) {
    guard let reel = ReportReelMaker.yesterday(library: browser.library) else { return }
    var facts = desk.facts[chat] ?? AssistantDesk.Facts()
    facts.reel = reel
    desk.facts[chat] = facts
  }

  func startBrief(_ prompt: String, carry: PersonalCarry, in chat: String? = nil) -> String? {
    let items = pendingForBrief()
    let briefChat = chat ?? threadID
    briefWaiting = BriefWaiting(threadID: briefChat, prompt: prompt, items: items)
    let told = items.filter { item in
      let chat = approvals.first { $0.id == item.cardID }?.threadID ?? briefChat
      return carry.admits(agent.readsPersonal(thread: chat))
    }
    // Nothing waiting: the card says so, and the reply may still be NOTHING NEW.
    return told.isEmpty ? nil : RelayBriefing.waiting(told)
  }
  /// A hand-off that holds the person's data: asked from a marked chat, or either chat marked.
  private func personal(_ record: AssistantHandoff) -> Bool {
    record.personal == true || agent.readsPersonal(thread: record.threadID) || agent.readsPersonal(thread: record.askedIn)
  }
  /// The reminders for a brief's goal lines: a goal with new findings whose checks answered in a
  /// chat that read the person's data goes in only as `carry` admits it.
  func briefGoals(now: Date, carry: PersonalCarry) -> [RelayReminder] {
    reminders.filter { reminder in
      guard reminder.goal?.fresh(now: now).isEmpty == false else { return true }
      let marked = (reminder.history ?? []).contains { run in run.thread.map { agent.readsPersonal(thread: $0) } == true }
      return carry.admits(marked)
    }
  }
  /// An attention line from a chat that read the person's data, when this chat cannot be marked.
  static let withheldAttention =
    "A run in a chat that used the user's data failed or waits for them. Its details are left out because Brok could not save that this chat holds them."

  /// Due reminders: a note shows in the panel and as a notification; a request queues as a
  /// turn that runs when Relay is idle, under the unattended protocol (RelayUnattended). Held
  /// while the kill switch pauses Relay; a paused schedule waits for the user to resume it.
  func tick(now: Date = Date()) {
    if Self.persists { research.tick() }
    sweepApprovals(now: now)
    endDueGoals(now: now)
    sweepHandoffs(now: now)
    checkMacAccess()
    learnIfIdle(now: now)
    tellMemoryMoved()
    checkWeeklyLimits(now: now)
    guard !state.paused else { return }
    drainScheduled()
    // Nothing comes due before the work ledger's launch recovery ran, nor while the last tick's
    // runs are still being written to it.
    guard workReady, !writingDue else { return }
    // Requests that came due after Stop Everything began are worded as missed while stopped.
    let stoppedAt = stoppedSince
    stoppedSince = nil
    let due: [RelayReminder] = reminders.filter { $0.paused != true && $0.due <= now }
    guard !due.isEmpty else { return }
    // Overdue by more than the grace, a request came due while the Mac slept, Brok was closed or
    // Stop Everything held it: it is listed once per schedule with Run now and Skip, never run late
    // unless it says so. One whose last run is still going is skipped.
    var runs: [RelayReminder] = []
    var others: [RelayReminder] = []
    for reminder in due {
      let missed = RelayMissedRun.isMissed(reminder, now: now)
        && !RoutineRuns.catchesUp(reminder, now: now, stoppedAt: stoppedAt)
      let skipped = reminder.skipsWhileBusy && isBusy(reminder.id)
      if reminder.action, !missed, !skipped { runs.append(reminder) } else { others.append(reminder) }
    }
    // What does not run moves on now. A run is written to the work ledger first, and its schedule
    // moves on only then: a crash in between comes due again at the same time, with the same key,
    // which writes nothing (`WorkLedger.scheduleKey`).
    advance(others, now: now)
    for reminder in others { fire(reminder, now: now, stoppedAt: stoppedAt) }
    guard !runs.isEmpty else { return }
    let turns: [(turn: ScheduledTurn, kind: WorkLedger.Kind, key: String)] = runs.map { reminder in
      (turn: ScheduledTurn(reminder: reminder, initiator: .scheduled, profileID: reminder.profileID),
       kind: WorkLedger.Kind.schedule, key: WorkLedger.scheduleKey(id: reminder.id, due: reminder.due))
    }
    writingDue = true
    let epoch = workEpoch
    Task { [weak self] in
      guard let self else { return }
      let queued = await self.writeWork(turns)
      self.writingDue = false
      self.advance(runs, now: now)
      self.enqueue(queued, epoch: epoch)
    }
  }
  /// One reminder that came due and does not run now: a missed request, a skipped one, or a
  /// plain reminder to show.
  private func fire(_ reminder: RelayReminder, now: Date, stoppedAt: Date?) {
    if reminder.action {
      if RelayMissedRun.isMissed(reminder, now: now) {
        listMissed(reminder, why: stoppedAt.map { reminder.due >= $0 } == true ? .stopped : .asleep)
      } else {
        recordScheduleRun(reminder, outcome: RelayReminder.skipped, result: "The last run was still going.")
      }
      return
    }
    dueReminders.append(reminder)
    // macOS already showed this occurrence while Brok was closed. Another one (already
    // due at quit, so macOS got the next) still notifies.
    if !ReminderHandoff.alreadyShown(shownWhileClosed, id: reminder.id, due: reminder.due) {
      TaskNotifications.shared.post(threadID: threadID, title: "Reminder", body: reminder.text, always: true, kind: .reminder)
    }
    shownWhileClosed[reminder.id] = nil
    showPanel()
  }
  /// Moves each of `fired` on to its next time (a one-time one leaves the list), while it is
  /// still as it came due: an edit or a pause made meanwhile stays as it is.
  private func advance(_ fired: [RelayReminder], now: Date) {
    guard !fired.isEmpty else { return }
    updateReminders { list in
      for reminder in fired {
        guard let index = list.firstIndex(where: { $0.id == reminder.id }), list[index].due == reminder.due,
          list[index].paused != true
        else { continue }
        if let next = list[index].next(after: now) { list[index].due = next } else { list.remove(at: index) }
      }
    }
  }
}
