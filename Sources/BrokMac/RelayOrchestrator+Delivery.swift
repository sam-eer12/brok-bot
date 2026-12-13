import AppKit
import Combine
import CoreGraphics
import BrokKit

/// The Main chat: resuming chats, the turn's frame, the welcome, asking Relay, and the messages held or
/// waiting for the next turn.
extension RelayOrchestrator {
  // MARK: Main chat

  var threadID: String { state.threadID }
  /// Every chat id that is Brok's own: each assistant's current chat and the chats it moved on
  /// from, read from every profile's state.json once, then kept current; and the hidden chats of
  /// light asks (RelayAsks.swift), so no task list, toast or notice shows them.
  var knownThreadIDs: Set<String> {
    if let knownCache { return knownCache.union(desk.hiddenThreads) }
    var ids: Set<String> = [state.threadID]
    var others: Set<String> = []
    ids.formUnion(state.pastThreadIDs ?? [])
    for profile in team.profiles where profile.id != team.activeID {
      if let other = browser.library.load(State.self, from: team.folder(profile.id) + "/state.json") {
        ids.insert(other.threadID)
        others.insert(other.threadID)
        ids.formUnion(other.pastThreadIDs ?? [])
      }
    }
    knownCache = ids
    otherCurrentCache = others
    return ids.union(desk.hiddenThreads)
  }

  /// One conversation per assistant: true when `id` is it (another assistant's becomes the active
  /// one). An earlier chat of Brok's, from before it kept one conversation, never becomes it
  /// again: it opens to read (History, a notification). Refused while Brok replies.
  @discardableResult func resumeChat(_ id: String) -> Bool {
    guard id != state.threadID else { return true }
    guard !working else { return false }
    // Another assistant's Main chat (a hand-off's, say) opens as that assistant, never as this one's.
    _ = knownThreadIDs
    guard otherCurrentCache?.contains(id) == true else { return false }
    cancelWelcome()
    let owner = team.profiles.first {
      $0.id != team.activeID && browser.library.load(State.self, from: team.folder($0.id) + "/state.json")?.threadID == id
    }
    return owner.map { switchTo($0.id) } ?? false
  }
  /// A deleted past chat of Brok's leaves its past chats. Whatever chat was deleted, what was
  /// learned in it is forgotten (SPEC 4.9).
  func forgetPast(_ id: String) {
    forgetChatMemory(id)
    guard state.pastThreadIDs?.contains(id) == true else { return }
    state.pastThreadIDs?.removeAll { $0 == id }
    knownCache = nil
    save()
  }
  /// A deleted task's chat leaves Brok's chat: its card goes, and it is no longer a task.
  func forgetChild(_ id: String) {
    guard isChild(id) else { return }
    state.children.removeAll { $0.threadID == id }
    save()
  }
  /// The chat has something to go back to (saved messages, or a live transcript).
  func hasMessages(_ id: String) -> Bool {
    agent.conversations.contains { $0.id == id && !$0.messages.isEmpty }
      || agent.hub.latest(for: id)?.transcript.isEmpty == false
  }
  /// Brok's earlier chats that still have something in them, newest first (Past chats): those
  /// it moved on from, and older ones known by their saved flag or scope. Never the current chat,
  /// another assistant's current chat or a task.
  var pastChats: [Conversation] {
    _ = knownThreadIDs
    let others = otherCurrentCache ?? []
    // A light ask's hidden chat is never a past chat (RelayAsks.swift).
    let hidden: Set<String> = desk.hiddenThreads
    return agent.conversations.filter {
      $0.id != threadID && !others.contains($0.id) && !hidden.contains($0.id) && !$0.messages.isEmpty && !isChild($0.id)
        && agent.isBrokChat($0)
    }.sorted { ($0.lastMessageAt ?? $0.updatedAt) > ($1.lastMessageAt ?? $1.updatedAt) }
  }
  /// Relay's own run while it works.
  var run: AgentRun? { agent.hub.run(for: threadID) }
  /// A hand-off being dispatched into this chat counts too, so a scheduled turn never races it,
  /// and so does another assistant's routine in its own chat (`ownerRun`): Brok's tools answer
  /// one turn at a time.
  var working: Bool { run != nil || sending || handoffsStarting.contains(threadID) || ownerRun != nil }
  /// The chat whose turn Brok's tools answer now: another assistant's Main chat while its
  /// routine runs there (`ownerRun`), else the chat on screen. Cards, the personal-read mark and
  /// receipts follow it.
  var turnThread: String { ownerRun?.thread ?? threadID }
  /// The frame of a turn starting on `thread` now, from the state its start just set.
  func frameNow(thread: String, readOutside: Bool, page: BrokPage? = nil) -> TurnFrame {
    TurnFrame(thread: thread, serial: turnSerial, admission: admissionTurn, unattended: runsUnattended,
              personWords: personWords, readOutside: readOutside, profile: turnProfileID, acting: actingProfile?.id,
              checkingIn: checkingIn, checkingGoal: checkingGoal, authority: turnAuthority, page: page)
  }
  /// The person's own click outside any turn (Settings › Recipes › Run): their frame on the chat
  /// on screen, held by nothing in `frames`.
  var clickFrame: TurnFrame {
    TurnFrame(thread: threadID, serial: 0, admission: .person, unattended: false, personWords: nil, readOutside: false,
              profile: team.activeID, acting: team.active?.id)
  }
  #if DEBUG
  /// RelayChecks: the page chip of the turn on the chat on screen; set opens a frame there to hold it.
  var turnPage: BrokPage? {
    get { frames[threadID]?.page }
    set { frames.begin(frameNow(thread: threadID, readOutside: frames[threadID]?.readOutside ?? false, page: newValue)) }
  }
  #endif
  /// The assistant whose turn runs now: a routine's owner, else the one Brok's turn acts for,
  /// else Brok (the main assistant) for the person's own requests.
  var turnProfileID: String { ownerRun?.profileID ?? actingProfile?.id ?? team.mainProfileID ?? RelayTeam.mainID }
  /// The assistant whose persona and places the turn's stable prompt names (RelayPrompt.stable).
  var turnProfile: RelayProfile? { ownerRun.map { profile(id: $0.profileID) } ?? team.active }
  /// The persona the turn's stable prompt carries: the routine owner's while `ownerRun` is set.
  var turnPersona: RelayPersona { ownerRun == nil ? persona : (ownerPersona ?? RelayPersona()) }
  /// The Main chat: the live run's transcript, else the saved thread.
  var transcript: [AgentMessage] {
    agent.hub.latest(for: threadID)?.transcript
      ?? agent.conversations.first { $0.id == threadID }?.messages ?? []
  }
  /// Called only by a visible in-window chat. The controller checks the same conditions again
  /// after the helper returns, so a person's message always takes precedence.
  func welcomeIfNeeded() { welcome.begin(self) }
  func cancelWelcome(suppress: Bool = false) { welcome.cancel(suppress: suppress) }
  func setWelcoming(_ value: Bool) { welcoming = value }
  #if DEBUG
  /// The actual lifecycle with a deterministic, tool-free generator and no window dependency.
  /// Only automated processes can use it; normal app instances retain the visibility checks.
  func welcomeForChecks(generate: @escaping BrokWelcome.Generator) {
    guard RunMode.automated else { return }
    welcome.begin(self, generate: generate)
  }
  func restoreWelcomeCheckState(_ saved: State) {
    guard RunMode.automated else { return }
    cancelWelcome()
    state = saved
    knownCache = nil
  }
  #endif
  /// Saves the reply without selecting this chat in AgentModel or changing sessions/active.json.
  /// The current main-thread id is saved too, so a relaunch cannot manufacture a second greeting.
  func recordWelcome(_ text: String, generated: Bool, provider: Provider, thread: String) {
    guard thread == threadID, !working, transcript.isEmpty else { return }
    let now = Date()
    let message = AgentMessage(role: "assistant", text: text, notice: generated ? nil : true)
    var conversations = agent.conversations
    if let index = conversations.firstIndex(where: { $0.id == thread }) {
      guard conversations[index].messages.isEmpty else { return }
      conversations[index].messages = [message]
      conversations[index].brok = true
      conversations[index].updatedAt = now
      conversations[index].lastMessageAt = now
    } else {
      var conversation = Conversation(id: thread, title: "Brok", messages: [message], provider: provider,
        mode: .anywhere, projectID: nil, remoteID: nil, scope: "", updatedAt: now)
      conversation.brok = true
      conversation.lastMessageAt = now
      conversations.insert(conversation, at: 0)
    }
    do {
      // Automated checks have an isolated library; explicit UI previews keep everything in memory.
      if !RunMode.previewing {
        let statePath = dir + "/state.json"
        try FileManager.default.createDirectory(
          at: browser.library.root.appendingPathComponent(statePath).deletingLastPathComponent(),
          withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try browser.library.save(state, to: statePath)
        try browser.library.save(conversations, to: "sessions/threads.json")
      }
      agent.conversations = conversations
      if agent.conversationID == thread, agent.messages.isEmpty { agent.messages = [message] }
      // An empty ended run can still be the transcript source until the next turn starts.
      agent.hub.latest(for: thread)?.transcript = [message]
      knownCache = nil
      objectWillChange.send()
    } catch {
      lastError = "Brok could not save its greeting: \(error.localizedDescription)"
    }
  }
  /// Delegated runs, newest first, that are still in the hub (this launch).
  var childRuns: [AgentRun] {
    let ids = Set(state.children.map(\.threadID))
    return agent.hub.runs.filter { ids.contains($0.spec.threadID) }.reversed()
  }
  func isChild(_ threadID: String) -> Bool { state.children.contains { $0.threadID == threadID } }
  func child(_ threadID: String) -> Child? { state.children.first { $0.threadID == threadID } }
  /// New work went to a run Brok started (agent_send): whether its routine steps may use a
  /// standing yes follows the turn that sent it, so work sent by a schedule, a link, an ask or a
  /// check-in never rides on one.
  func noteSteered(_ threadID: String, byPerson: Bool) {
    guard let i = state.children.firstIndex(where: { $0.threadID == threadID }) else { return }
    let now: Bool? = byPerson ? true : nil
    guard state.children[i].byPerson != now else { return }
    state.children[i].byPerson = now
    save()
  }

  /// A message from the user. "stop" stops everything at once. While Relay works, a message is
  /// a correction: the turn stops and starts again with it (the native session keeps what was
  /// done), unless `interrupt` is off, when it waits for the turn to finish (the panel's "After
  /// this", and scheduled requests, which never cut into the user's own turn).
  /// `page` is the tab the message's page chip stands for (or ⌥⌘E's chip with text): the turn
  /// carries its title and site, `current_page` may read it, and “do it here” may act in it,
  /// after asking. Nothing else ever names a tab for Brok. `userMessage` is false for
  /// paired-app automation, which must not count toward teaching about the person’s activity.
  /// `limitRetry`: it is sent again from a usage-limit hold, so meeting the limit again never
  /// sends it by itself (UsageLimit.plan). True when the words start a reply or wait behind one;
  /// a command, held or refused words do not.
  @discardableResult
  func ask(_ text: String, attachments: [BrokAttachment] = [], trail: BrokAttachment? = nil, interrupt: Bool = false,
           page: BrokPage? = nil, inWindow: Bool = true, userMessage: Bool = true, limitRetry: Bool = false,
           request: String? = nil) -> Bool {
    // Nobody signed in: nothing starts or waits, from any caller.
    let page = attachments.compactMap(\.page).last ?? page
    var prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if prompt.isEmpty && !attachments.isEmpty { prompt = BrokAttachment.noWords }
    guard !prompt.isEmpty else { return false }
    // A key never goes to a model (T7). The message boxes say so before they give up their words
    // (`messagePlan`), and Edit before it rewinds (`rerun`); this stops a person's message that
    // reaches `ask` any other way.
    if userMessage, ComposerGuard.looksLikeKey(prompt) {
      lastError = ComposerGuard.keyRefusal
      return false
    }
    // The person is here and writing: what was unread here is read.
    if userMessage { chatRead(silent: true) }
    cancelWelcome()
    if userMessage && inWindow { HintCenter.shared.recordInteraction() }
    lastError = nil
    unsent = []
    heldNotice = nil
    // The line under the last reminder belongs to that turn; the next one moves on, and so do
    // the collapsed answers of that turn.
    reminderNotice = nil
    answered = []
    // "/login" is the AI app's own sign-in, never words for the model: the Connect job starts
    // for the app this chat thinks with, in every harness (ConnectNeed.aiApp's open). It comes
    // before the cards are cleared, so the message an AI app card holds still goes after it.
    if userMessage, attachments.isEmpty, prompt.lowercased() == "/login" {
      ConnectNeed.aiApp(assistantEngine(team.active).provider).open()
      return false
    }
    // The person's next message replaces the connect cards; a paired app's request does not.
    if userMessage { clearConnectCards() }
    // What this message names with "@" (`@Mac`, `@Notes`…) is what its work may use there
    // without asking; it replaces what the last message named (MacUse).
    let namedUses: Set<MacUse> = userMessage ? MacUse.named(in: prompt) : []
    if userMessage { noteMacUses(namedUses, in: threadID) }
    stopNotice = nil
    // "@Writer and @Scout, …": each one tagged takes a turn in this chat (RelayGroupTurn.swift).
    if userMessage, attachments.isEmpty, trail == nil, page == nil, startGroupTurn(prompt) { return true }
    // The chat it was written in, and its assistant, before "@Writer …" switches to Writer's.
    let origin = threadID
    let originAssistant = team.activeID
    // “@Writer …” goes to Writer's Main chat and “@Trip …” to that team's responder: the person's
    // own words only, never automation (TeamMention).
    if userMessage, TeamMention.parse(prompt, in: team) != nil {
      // “@Writer stop” from a chat too busy to switch still stops Writer's seats asked here.
      if attachments.isEmpty, !canSwitchAssistant, let to = recipient(of: prompt), to.id != team.activeID,
        RelayStop.kind(to.rest) == .reply
      {
        stopSeats(askedIn: origin, to: to.id)
        return false
      }
      guard let routed = routeMention(prompt, attachments: attachments) else { return false }
      prompt = routed
      // "@Writer …" moved to Writer's chat: what the message named goes there too.
      if threadID != origin { noteMacUses(namedUses, in: threadID) }
    }
    // The person talking to Relay again lifts the kill switch's pause; a paired app's request
    // never does (it waits until the person resumes Brok).
    if state.paused {
      guard userMessage else { return false }
      resume()
    }
    // A bare “stop” ends only the reply; its tasks keep going. “Stop everything” stops all.
    switch attachments.isEmpty ? RelayStop.kind(prompt) : nil {
    case .everything?:
      stopEverything(pause: true)
      note("Stopped everything", .user)
      return false
    case .reply?:
      cancelWelcome(suppress: true)
      BrokChatSetup.shared.cancelPending(self)
      // The side seats answering this chat stop too: all of them, or the named assistant's.
      let seats = stopSeats(askedIn: origin, to: team.activeID != originAssistant ? team.activeID : nil)
      if working {
        stopReply()
      } else if seats == 0 {
        stopNotice = .idle(working: liveTasks, others: otherLiveTasks)
      } else {
        stopNotice = .stoppedReply(working: liveTasks, others: otherLiveTasks)
      }
      return false
    case nil: break
    }
    if userMessage && inWindow {
      let answeringSetup = BrokChatSetup.shared.prepareForMessage(self)
      if attachments.isEmpty && BrokChatSetup.shared.handleText(prompt, relay: self, answeringQuestion: answeringSetup) { return false }
      if BrokChatSetup.shared.requiresChoice(self) {
        held.append(Held(message: HeldMessage(id: request ?? UUID().uuidString, text: prompt, at: Date(), reason: .noAI),
          attachments: attachments, page: page, inWindow: true, userMessage: true))
        return false
      }
    }
    // "Stop suggesting routines" is a host intent: the switch goes off with no model turn. The
    // person's own words otherwise count toward a routine offer (RelayRoutineOffers.swift).
    if userMessage, attachments.isEmpty, RoutineOffers.stopsSuggestions(prompt), stopSuggestingRoutines(prompt) { return false }
    if userMessage { noteRoutineRequest(prompt) }
    // If startup CLI probing is still running, wait for it before holding as `.noAI` or sending.
    if BrokSurface.checking(agent) {
      let capturedPrompt = prompt
      let capturedAttachments = attachments
      let capturedTrail = trail
      let capturedInterrupt = interrupt
      let capturedPage = page
      let capturedInWindow = inWindow
      let capturedUserMessage = userMessage
      let capturedLimitRetry = limitRetry
      let capturedRequest = request
      Task { @MainActor [weak self] in
        await HarnessRegistry.shared.waitForStartupProbe()
        guard let self else { return }
        _ = self.ask(
          capturedPrompt,
          attachments: capturedAttachments,
          trail: capturedTrail,
          interrupt: capturedInterrupt,
          page: capturedPage,
          inWindow: capturedInWindow,
          userMessage: capturedUserMessage,
          limitRetry: capturedLimitRetry,
          request: capturedRequest)
      }
      return true
    }
    // No AI app, or offline: the message is held, never lost (F10, F12). A request going again
    // keeps its id, so the journal still knows its steps when it leaves the hold.
    if let reason = HeldMessage.reason(connected: BrokSurface.connected(agent), online: networkOnline()) {
      held.append(Held(message: HeldMessage(id: request ?? UUID().uuidString, text: prompt, at: Date(), reason: reason),
                       attachments: attachments, page: page, inWindow: inWindow, userMessage: userMessage))
      return false
    }
    if working {
      // No queue: the person's plain message takes a side seat now (RelaySideSeats.swift). Files,
      // a page or a screen trail need this chat's own turn, and ⌥Return stops the reply for it.
      if userMessage, !interrupt, attachments.isEmpty, trail == nil, page == nil {
        startSideSeat(prompt)
        return true
      }
      // The person's own words go into the reply that runs, where its engine reads them now
      // (RunSteering.path). Its consent words and grants stay as the turn started with.
      if !interrupt, let run, run.spec.initiator != .handoff, agent.hub.takesWords(run),
        RunSteering.path(
          agent.hub.steerWire(run), carriesContext: !attachments.isEmpty || trail != nil || page != nil,
          othersWaiting: !pending.isEmpty || approvals.contains { $0.threadID == threadID }, byPerson: userMessage) == .intoTurn
      {
        if userMessage { noteCorrection(prompt, thread: threadID) }
        agent.hub.steer(run, prompt) { [weak self] unread in self?.keepForNextTurn(unread, inWindow: inWindow) }
        return true
      }
      pending.append(prompt)
      pendingContext.append((attachments, trail, page, inWindow, userMessage, limitRetry, request))
      if interrupt { interruptForPending() }
      return true
    }
    // Only a message that starts a turn closes the cards this chat waited on: one typed while a
    // card waits queues behind it (TurnActivity's "Answer the card first"), never answers it.
    if userMessage { personSpoke(thread: threadID) }
    turn(prompt, attached: attachments + [trail].compactMap { $0 }, page: page, userMessages: userMessage ? 1 : 0,
         windowMessages: userMessage && inWindow ? 1 : 0, byPerson: userMessage,
         request: userMessage
           ? Held(message: HeldMessage(id: request ?? UUID().uuidString, text: prompt, at: Date(), reason: .usageLimit),
                  attachments: attachments, page: page, inWindow: inWindow, userMessage: userMessage, retried: limitRetry) : nil)
    return true
  }
  /// Words a running reply took and never read wait ahead of the others, for the next turn.
  private func keepForNextTurn(_ texts: [String], inWindow: Bool) {
    pending.insert(contentsOf: texts, at: 0)
    pendingContext.insert(contentsOf: texts.map { _ in ([], nil, nil, inWindow, true, false, nil) }, at: 0)
  }
  /// Stops what runs so the words that wait go now, as the next turn.
  private func interruptForPending() {
    // A task handed over from another assistant finishes first: the message waits for it.
    if let run, run.spec.initiator != .handoff {
      redirecting = true
      if ownerRun == nil { interruptedWork = activeScheduled?.ledgerID }
      agent.hub.stop(run)
    } else if let owner = ownerRun, let other = agent.hub.run(for: owner.thread) {
      // Another assistant's routine runs in its own chat: the person's words go first, as they
      // do over a scheduled turn in this chat. It runs once more after the person's turn.
      interruptedWork = activeScheduled?.ledgerID
      agent.hub.stop(other)
    }
  }
  /// Send now, on a queued message, can act: a reply runs in this chat that may be cut short. A
  /// handed-over task finishes first, a turn still starting has nothing to stop, and another
  /// assistant's routine is never cut short from here (as ⌥Return).
  var canSendPendingNow: Bool { replyingHere && run.map { $0.spec.initiator != .handoff } == true }
  /// Send now, on a queued message: what ⌥Return does for words still in the box. No AI app
  /// takes words into a turn that is running, so the reply stops, keeping the work done, and
  /// every message that waits goes at once, in order, as the next turn.
  func sendPendingNow() {
    guard canSendPendingNow, !pending.isEmpty else { return }
    interruptForPending()
  }
  /// What held messages can do now: those written within 30 minutes send once what held them
  /// clears; older ones wait for Send now or Discard. Runs when an AI app connects or the network
  /// comes back.
  func releaseHeld(now: Date = Date()) {
    // UI previews never send a held message. While Stop Everything has Brok paused nothing
    // goes by itself: a send would lift the pause (`ask`), and only the person resumes. Signed
    // out, a held message stays held for the next sign-in.
    guard !RunMode.previewing, !state.paused else { return }
    continueSignedIn(now: now)
    guard !held.isEmpty else { return }
    // An AI app that just connected can take a chat its usage limit held.
    offerElsewhereAgain()
    // An AI app that Connect has just installed is not signed in yet: `connected` leaves it out
    // until Connect finishes (`AgentModel.canThink`).
    let connected = BrokSurface.connected(agent) && !BrokChatSetup.shared.requiresChoice(self)
    let online = networkOnline()
    // A hold kept for one chat (`holdPendingSignedOut`) goes only while that chat is on screen,
    // with its own assistant; a hold for no chat goes in the chat on screen, as before.
    for item in held where (item.scheduled != nil || item.message.threadID == nil || item.message.threadID == threadID)
      && HeldMessage.next(item.message, connected: connected, online: online, now: now) == .send {
      held.removeAll { $0.id == item.id }
      let notice = HeldMessage.sendingLine(item.message.reason)
      // The first goes now; any after it waits for that reply (as Send when done).
      ask(item.message.text, attachments: item.attachments, interrupt: false, page: item.page, inWindow: item.inWindow,
          userMessage: item.userMessage, request: item.id)
      heldNotice = notice
    }
  }
  /// An AI app card's message goes once the app the next turn uses can answer: the one that
  /// refused after its sign-in (here or elsewhere), or another app picked from the card. The same
  /// message, once, as Continue sends it (`continueAfterConnect`). As with a held message, only
  /// within 30 minutes of being written; an older one waits for Continue.
  private func continueSignedIn(now: Date) {
    guard let cards = connectCards, cards.threadID == threadID, !cards.needs.isEmpty,
      now.timeIntervalSince(cards.request.message.at) <= HeldMessage.window,
      cards.needs.allSatisfy({ need in
        if case .aiApp = need { return agent.canThink(assistantEngine(team.active).provider) }
        return false
      })
    else { return }
    continueAfterConnect(byPerson: false)
  }
  /// Messages that waited behind a turn the AI app's sign-in stopped wait for the sign-in too,
  /// each with what it carried. A paired app's request is never held; its waiting files go.
  func holdPendingSignedOut(thread: String) {
    for (index, text) in pending.enumerated() where pendingContext.indices.contains(index) {
      let context = pendingContext[index]
      guard context.userMessage else {
        ComposerContext.discard(context.attachments.flatMap(\.filePaths), keeping: [])
        continue
      }
      held.append(Held(
        message: HeldMessage(text: text, at: Date(), reason: .noAI, threadID: thread),
        attachments: context.attachments, page: context.page, inWindow: context.inWindow, userMessage: true,
        retried: context.retried))
    }
    pending = []
    pendingContext = []
  }
  /// Send now, on a held message: it goes (or is held again, written now, if still blocked).
  func sendHeld(_ id: String) {
    guard let item = held.first(where: { $0.id == id }) else { return }
    held.removeAll { $0.id == id }
    ask(item.message.text, attachments: item.attachments, page: item.page, inWindow: item.inWindow,
        userMessage: item.userMessage, request: item.id)
  }
  /// Discard, on a held message. Its waiting document files go with it.
  func discardHeld(_ id: String) {
    if let item = held.first(where: { $0.id == id }) {
      ComposerContext.discard(item.attachments.flatMap(\.filePaths), keeping: [])
      if let scheduled = item.scheduled {
        note("Cancelled scheduled request \(Self.short(scheduled.reminder.text)) while it waited for the usage limit", .user)
      }
    }
    held.removeAll { $0.id == id }
  }
}
