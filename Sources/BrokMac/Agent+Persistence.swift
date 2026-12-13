import Foundation
import BrokKit
import BrokHarness
import SwiftUI

/// A thread's transcript and its saved record: lines Brok writes into a thread, condensing and
/// rewinding, selecting, opening, clearing, deleting and saving threads.
extension AgentModel {
  /// A line Brok itself writes into a thread (a detached job in an assistant's computer ended,
  /// ComputerHost): shown and saved like a reply, never sent as a turn and never starting one.
  /// True once it is in; false while the thread works, since a turn in flight writes its own reply
  /// at the end of the transcript (the caller tries again when it is idle); nil when no such thread
  /// is known.
  func hasNotice(_ id: String, into threadID: String) -> Bool {
    let transcript = threadID == conversationID ? messages : conversations.first { $0.id == threadID }?.messages ?? []
    return transcript.contains { $0.id == id && $0.notice == true }
  }

  /// Whether a "Sessions finished" card in the thread already holds this row.
  func hasFinish(_ id: String, into threadID: String) -> Bool {
    let transcript = threadID == conversationID ? messages : conversations.first { $0.id == threadID }?.messages ?? []
    return transcript.contains { $0.finished?.contains { $0.id == id } == true }
  }

  /// A turn in another app that ended with no report, as a row on the "Sessions finished" card at
  /// the end of the thread (`SessionFinishes`): it joins the card while that is still the last
  /// message, else starts one. Saved and shown like `postNotice`, with its answers: true once in,
  /// false while the thread works or its save failed, nil when no such thread is known.
  func postFinish(_ row: SessionFinish, into threadID: String) -> Bool? {
    guard let browser else { return false }
    guard hub.run(for: threadID) == nil else { return false }
    let selected = threadID == conversationID
    guard selected || conversations.contains(where: { $0.id == threadID }) else { return nil }
    if hasFinish(row.id, into: threadID) {
      // Saved just before a quit, or in memory after a failed write: save again, never add twice.
      if selected { return saveConversation() }
      do { try browser.library.save(conversations, to: "sessions/threads.json"); return true }
      catch { self.error = error.localizedDescription; return false }
    }
    func join(_ list: inout [AgentMessage]) {
      if let last = list.last, last.notice == true, let rows = last.finished {
        var card = last
        card.finished = SessionFinishes.adding(row, to: rows)
        card.text = SessionFinishes.text(card.finished ?? [])
        list[list.count - 1] = card
      } else {
        var card = AgentMessage(role: "assistant", text: SessionFinishes.text([row]), notice: true)
        card.id = row.id
        card.finished = [row]
        list.append(card)
      }
    }
    if let latest = hub.latest(for: threadID) { join(&latest.transcript) }
    if selected {
      join(&messages)
      return saveConversation()
    }
    guard let i = conversations.firstIndex(where: { $0.id == threadID }) else { return nil }
    let before = conversations[i].tail
    join(&conversations[i].messages)
    conversations[i].lastMessageAt = ThreadActivity.lastMessageAt(
      stored: conversations[i].lastMessageAt, previous: before, current: conversations[i].tail)
    conversations[i].updatedAt = Date()
    do { try browser.library.save(conversations, to: "sessions/threads.json") } catch {
      self.error = error.localizedDescription
      return false
    }
    return true
  }

  func postNotice(_ text: String, into threadID: String, waitingSession: String? = nil, images: [String]? = nil,
                  about session: String? = nil, reel: ReportReel? = nil, report: FinishReport? = nil, id: String? = nil) -> Bool? {
    guard let browser else { return false }
    guard hub.run(for: threadID) == nil else { return false }
    let selected = threadID == conversationID
    guard selected || conversations.contains(where: { $0.id == threadID }) else { return nil }
    if let id, hasNotice(id, into: threadID) {
      // A previous delivery may have saved the chat just before the app quit, or failed its
      // disk write after updating memory. Retry the save, never append a second message.
      if selected { return saveConversation() }
      do { try browser.library.save(conversations, to: "sessions/threads.json"); return true }
      catch { self.error = error.localizedDescription; return false }
    }
    var message = AgentMessage(role: "assistant", text: text, notice: true)
    if let id { message.id = id }
    message.waitingSession = waitingSession
    message.images = images
    message.aboutSession = session
    message.reel = reel
    message.report = report
    // A newer update from the same session replaces the one still at the end of the chat, so a
    // session working in a loop is one line that stays current, not a stack of them.
    func replaces(_ list: [AgentMessage]) -> Bool {
      guard let session, let last = list.last else { return false }
      return last.notice == true && last.aboutSession == session
    }
    if let latest = hub.latest(for: threadID) {
      if replaces(latest.transcript) { latest.transcript.removeLast() }
      latest.transcript.append(message)
    }
    if selected {
      if replaces(messages) { messages.removeLast() }
      messages.append(message)
      return saveConversation()
    }
    guard let i = conversations.firstIndex(where: { $0.id == threadID }) else { return nil }
    let before = conversations[i].tail
    if replaces(conversations[i].messages) { conversations[i].messages.removeLast() }
    conversations[i].messages.append(message)
    conversations[i].lastMessageAt = ThreadActivity.lastMessageAt(
      stored: conversations[i].lastMessageAt, previous: before, current: conversations[i].tail)
    conversations[i].updatedAt = Date()
    do { try browser.library.save(conversations, to: "sessions/threads.json") } catch {
      self.error = error.localizedDescription
      return false
    }
    return true
  }
  /// Undo on a condensed divider: the folded messages go back exactly as they were and the
  /// summary goes, in the saved thread and in the ended run the Brok surface shows. On the newest
  /// summary, while no turn has started another session and the session scope is unchanged, the
  /// thread resumes the session the fold left; an older one predates later folds, so the thread
  /// stays fresh. Nothing changes while the thread works.
  /// Compact on the context meter: the thread's last finished turn folds now, as it would past the
  /// threshold, with the same Undo. Here because `remoteID` and `persistThread` are private.
  @discardableResult func compactNow(_ threadID: String) -> Bool {
    guard hub.run(for: threadID) == nil, let run = hub.latest(for: threadID), condenseIfDue(run, force: true) else { return false }
    if threadID == conversationID {
      messages = run.transcript
      remoteID = nil
      saveConversation()
    } else {
      persistThread(run, startsFresh: true)
    }
    return true
  }
  func undoCondense(_ summaryID: String, in threadID: String) {
    guard hub.run(for: threadID) == nil, let browser else { return }
    let selected = threadID == conversationID
    let current = selected ? messages : (conversations.first(where: { $0.id == threadID })?.messages ?? [])
    guard let range = current.first(where: { $0.id == summaryID })?.condensed,
      let restored = ChatCondense.undo(current, summaryID: summaryID)
    else { return }
    let newest = current.last(where: { $0.condensed != nil })?.id == summaryID
    if let run = hub.latest(for: threadID), let back = ChatCondense.undo(run.transcript, summaryID: summaryID) {
      run.folded = false
      run.transcript = back
    }
    if selected {
      messages = restored
      if remoteID == nil, newest, sessionScope == range.scope { remoteID = range.session }
      // No message was written: the thread keeps its place in the recent lists.
      let at = conversations.first { $0.id == threadID }?.lastMessageAt
      saveConversation()
      if let i = conversations.firstIndex(where: { $0.id == threadID }) {
        conversations[i].lastMessageAt = at
        try? browser.library.save(conversations, to: "sessions/threads.json")
      }
    } else if let i = conversations.firstIndex(where: { $0.id == threadID }) {
      conversations[i].messages = restored
      if conversations[i].remoteID == nil, newest, conversations[i].scope == range.scope {
        conversations[i].remoteID = range.session
      }
      conversations[i].updatedAt = Date()
      do { try browser.library.save(conversations, to: "sessions/threads.json") } catch {
        self.error = error.localizedDescription
      }
    }
  }
  /// Edit and rerun, before the edited words go again: the thread's run stops, every open card
  /// of it is declined, its "Work here" yeses, the sign-ins grant, a tab handed back, the edit
  /// answers of the replaced turns (EditReview.rewound) and a parked process (with the
  /// capability its earlier answers live on) go, the native session is left so the harness
  /// cannot resume the replaced turns, its queue is cleared, and the transcript ends before
  /// `messageID` (ChatCondense.before). The next run starts a new capability, so every step is
  /// minted and asked again; nothing answered before carries over. The ended runs' records stay
  /// in Activity. Returns how many queued messages went, or nil (and changes nothing) when the
  /// message is not one of the user's in the thread, or the thread follows another app's chat.
  func rewind(_ messageID: String, in threadID: String) -> Int? {
    guard let browser else { return nil }
    let selected = threadID == conversationID
    let stored = { self.conversations.first(where: { $0.id == threadID }) }
    let live = hub.run(for: threadID)?.transcript ?? (selected ? messages : stored()?.messages ?? [])
    guard live.contains(where: { $0.id == messageID && $0.role == "you" }),
      (selected ? link : stored()?.link) == nil
    else { return nil }
    if selected { cancel() } else if let run = hub.run(for: threadID) { hub.stop(run) }
    RelayOrchestrator.shared?.declineApprovals(thread: threadID)
    // A “Work here” yes from this chat's earlier turns: the rerun asks for the tab again.
    if let relay = RelayOrchestrator.shared {
      relay.workHereAllowed = relay.workHereAllowed.filter { !$0.hasPrefix(threadID + "|") }
    }
    WebTaskGrant.shared.revoke(thread: threadID)
    browser.handBacks[threadID] = nil
    // The dropped hand-back may have been the last tab using a sign-ins task's store.
    browser.taskStores.release()
    let cleared = flow.clearQueue(threadID)
    let current = selected ? messages : stored()?.messages ?? []
    let kept = ChatCondense.before(current, messageID) ?? current
    EditReview.shared.rewound(thread: threadID, keeping: Set(kept.map(\.id)))
    // Brok's chat and a task's view show the latest run's transcript; the run left that session.
    if let run = hub.latest(for: threadID) {
      run.transcript = ChatCondense.before(run.transcript, messageID) ?? kept
      run.remoteID = nil
    }
    summaries[threadID] = nil
    // The checkpoint the stopped turn saved stays (TaskCheckpointCache.action), so Try again
    // resumes from it instead of starting over.
    if TaskCheckpointCache.action(for: .rewound) == .clear { hub.checkpoints.clear(threadID: threadID) }
    if selected {
      messages = kept
      remoteID = nil
      outcomeSummary = nil
      saveConversation()
    } else if let i = conversations.firstIndex(where: { $0.id == threadID }) {
      conversations[i].messages = kept
      conversations[i].remoteID = nil
      conversations[i].updatedAt = Date()
      do { try browser.library.save(conversations, to: "sessions/threads.json") } catch {
        self.error = error.localizedDescription
      }
    }
    syncSelection()
    return cleared
  }
  /// Edit and rerun on the selected thread: `rewind`, then the new words go through `send` like
  /// any message (without the composer's chips). If the send is refused they wait in the composer.
  func rerun(_ messageID: String, text: String) {
    let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty, let cleared = rewind(messageID, in: conversationID) else { return }
    MessageEdit.announce(cleared: cleared)
    error = nil
    send(prompt, chips: .empty)
    if error != nil && !running && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft = prompt }
  }
  /// `running` describes the selected thread only; other threads keep running in the hub.
  func syncSelection() {
    let run = hub.run(for: conversationID)
    let active = routing != nil || run != nil || linked.replyThread == conversationID
    if running != active { running = active }
    if let run, status != run.phase { status = run.phase }
  }
  /// Stops the selected thread's run. Other runs continue.
  func cancel() {
    routing?.cancel()
    routing = nil
    structured.cancel()
    if let run = hub.run(for: conversationID) { hub.stop(run) }
    if linked.replyThread == conversationID { linked.stopReply() }
    status = "Stopped"
    syncSelection()
  }
  /// Starts the draft in a new thread while the selected one keeps running.
  func sendAsNewThread() {
    let text = draft
    let actions = allowActions
    let edits = allowProjectEdits
    let plan = ComposerContext.shared.planMode
    let chips = ComposerContext.shared.take()
    // The draft keeps the engine picked for it, not the default a new chat starts on.
    let engine = RoutedChoice(provider: provider, model: model, effort: effort)
    clear()
    provider = engine.provider
    model = engine.model
    effort = engine.effort
    allowActions = actions
    allowProjectEdits = edits
    ComposerContext.shared.planMode = plan
    draft = text
    send(chips: chips)
    // Not sent (for example no CLI): the chips stay in the composer of the new thread.
    if !running && !draft.isEmpty { ComposerContext.shared.put(chips) }
  }
  func openThread(_ id: String) {
    if let item = conversations.first(where: { $0.id == id }) { openConversation(item) }
  }
  func deleteThread(_ id: String) {
    guard hub.run(for: id) == nil, let browser else { return }
    RelayOrchestrator.shared?.research.forget(thread: id)
    if TaskCheckpointCache.action(for: .threadDeleted) == .clear { hub.checkpoints.clear(threadID: id) }
    if id == conversationID { clear() }
    // Brok's current chat never points at a deleted one: it starts a new chat.
    if let brok = RelayOrchestrator.shared {
      if brok.threadID == id { brok.newChat(force: true) } else { brok.forgetPast(id) }
      // A task's chat: its card in Brok's chat goes too.
      brok.forgetChild(id)
    }
    // Its chip and record leave the Working strip and the Brok row; its view, if shown, goes
    // back to Brok's chat.
    BrokTray.shared.forget([id])
    if BrokSurface.main.view == .task(id) { BrokRouter.backToChat() }
    openThreads.removeAll { $0 == id }
    openThreadStubs[id] = nil
    conversations.removeAll { $0.id == id }
    summaries[id] = nil
    ComposerContext.shared.forget(thread: id)
    CollectedPages.forget(owners: [id])
    browser.secureCards.threadClosed(id)
    do { try browser.library.save(conversations, to: "sessions/threads.json") } catch {
      self.error = error.localizedDescription
    }
  }
  func clear() {
    let left = routedFrom
    routing?.cancel()
    routing = nil
    saveConversation()
    WebTaskGrant.shared.revoke(thread: conversationID)
    conversationID = UUID().uuidString
    brokChat = false
    outcomeSummary = nil
    messages = []
    remoteID = nil
    sessionScope = ""
    link = nil
    worktree = nil
    useWorktree = false
    forkLinkedNext = false
    linked.follow()
    routeChoices = []
    allowActions = Self.remembered(.actions)
    // A Mac-actions grant from one thread's panel does not carry into another thread.
    allowMacActions = Self.remembered(.mac)
    allowProjectEdits = Self.remembered(.edits)
    permission = .supervised
    // Plan mode belongs to a thread; a new thread starts without it.
    ComposerContext.shared.planMode = false
    error = nil
    if autoRouting {
      // A new thread chooses its own destination again.
      mode = .auto
      projectID = nil
      autoRouting = false
    }
    // A new chat starts on Settings' default; a new Auto thread goes back to the harness chosen
    // before Auto moved the one just left.
    let start = (mode == .auto ? left : nil) ?? taskDefault
    provider = start.provider
    model = start.model
    effort = start.effort
    routedFrom = nil
    syncSelection()
    saveConversation()
  }
  func restore(_ item: Conversation) {
    transcriptUpdates.cancel()
    pendingMirror = nil
    conversationID = item.id
    brokChat = item.brok == true || isBrokChat(item)
    messages = item.messages
    // A chat on an app Brok no longer has moves to the usual default.
    let known = Provider.allCases.contains(item.provider)
    provider = known ? item.provider : taskDefault.provider
    mode = item.mode
    model = known ? item.model ?? "" : taskDefault.model
    effort = known ? item.effort ?? "medium" : taskDefault.effort
    permission = item.permission.flatMap(RunPermissionMode.init(rawValue:)) ?? .supervised
    draft = item.draft ?? ""
    projectID = item.projectID
    includePage = item.withPage ?? false
    worktree = item.worktree
    useWorktree = item.worktree != nil
    remoteID = item.remoteID
    sessionScope = item.scope
    // A chat that followed an app Brok no longer has goes on here with what it already shows.
    link = item.link.flatMap { HarnessDriver(rawValue: $0.driver) == nil ? nil : $0 }
    // Development imports used native-v1 before main introduced SessionLink. Preserve their
    // native identity and hand following to the same monitor as newly linked conversations.
    if link == nil, item.scope.hasPrefix("native-v1|"), let id = item.remoteID, let driver = item.provider.driver {
      if let found = SessionHistoryStore.shared.history.sessions.first(where: { $0.provider == driver.rawValue && $0.id == id }) {
        link = LinkedSessions.link(for: found)
      }
      if link == nil && (driver == .claude || driver == .codex) { link = SessionLink(driver: driver.rawValue, nativeID: id) }
      if link != nil { sessionScope = Self.adoptScope(provider) }
    }
    routedFrom = item.routedFrom
    forkLinkedNext = false
    autoRouting = item.autoRouting ?? (item.mode == .auto)
    ComposerContext.shared.planMode = item.plan ?? false
    if let run = hub.run(for: item.id) { messages = run.transcript }
    outcomeSummary = summaries[item.id]
    syncSelection()
    linked.follow()
  }
  #if DEBUG
    /// Previews: the open thread shows a linked chat; nothing is read.
    /// As openLinked leaves a thread: on the chat's own harness and session.
    func previewLink(_ link: SessionLink) {
      self.link = link
      if let driver = HarnessDriver(rawValue: link.driver) { provider = Provider(driver) }
      remoteID = link.nativeID
    }
  #endif
  /// The run reported a new native session (a copy, or a resume under a new id): a linked thread
  /// follows it from now on.
  func linkedSessionMoved(to id: String, by run: AgentRun) {
    remoteID = id
    // Only the linked chat's own harness moves the link; another one's session is not that chat.
    guard let link, link.nativeID != id, link.driver == run.spec.provider.driver?.rawValue else { return }
    self.link = link.moved(to: id)
    forkLinkedNext = false
    linked.follow()
  }
  /// The open thread follows another app's chat that its own CLI answers (LinkedSessions).
  var repliesInApp: Bool {
    guard let link, mode == .project, link.driver == provider.driver?.rawValue, remoteID == link.nativeID else { return false }
    return LinkedSessions.repliesInApp(link)
  }
  /// The thread goes on in `id`, a native copy of its linked chat, which only Brok writes.
  func continueLinked(in id: String, file: String? = nil) {
    guard let link else { return }
    remoteID = id
    sessionScope = Self.adoptScope(provider)
    self.link = link.moved(to: id, file: file)
    saveConversation()
    linked.follow()
  }
  func openConversation(_ item: Conversation) {
    // Brok's chats and tasks open where Brok is (BrokRouter), never as a task tab.
    if !BrokRouter.opensDirectly, isBrokThread(item.id, item: item) {
      BrokRouter.open(threadID: item.id)
      return
    }
    if item.id == conversationID {
      browser?.section = ShellSection.thread
      return
    }
    routing?.cancel()
    routing = nil
    saveConversation()
    WebTaskGrant.shared.revoke(thread: conversationID)
    allowActions = Self.remembered(.actions)
    allowMacActions = Self.remembered(.mac)
    allowProjectEdits = Self.remembered(.edits)
    autoRouting = false
    error = nil
    restore(item)
    browser?.section = ShellSection.thread
    saveConversation()
  }
  func selectProject(_ id: String) {
    if projectID != id || running { clear() }
    projectID = id
    mode = .project
    includePage = false
    autoRouting = false
    // Clicks and typing follow the user's remembered choice, as in every other task. Project edits
    // start off: ComposerFlow turns them on for a project the user allowed before, with a notice.
    allowActions = Self.remembered(.actions)
    allowMacActions = Self.remembered(.mac)
    allowProjectEdits = false
    browser?.section = ShellSection.thread
  }
  @discardableResult func saveConversation() -> Bool {
    // A save can happen between display frames. Keep every received delta in the saved
    // thread even while presentation is coalescing a fast provider stream.
    transcriptUpdates.flush()
    guard let browser else { return false }
    var item = Conversation(
      id: conversationID,
      title: String(messages.first.map { $0.text.isEmpty ? ($0.attached?.first ?? "") : $0.text }?.prefix(100) ?? "New conversation"),
      messages: messages, provider: provider, mode: mode, projectID: projectID, remoteID: remoteID,
      scope: sessionScope, updatedAt: Date(), autoRouting: autoRouting,
      model: model, effort: effort, draft: draft, plan: ComposerContext.shared.planMode,
      permission: permission == .supervised ? nil : permission.rawValue,
      withPage: includePage ? true : nil)
    item.link = link
    item.worktree = worktree
    item.routedFrom = routedFrom
    // Only a changed transcript moves lastMessageAt; opening or re-saving a thread does not.
    let stored = conversations.first { $0.id == conversationID }
    // The record is rebuilt on every save: Brok's flag is carried like link and routedFrom.
    item.brok = brokChat ? true : stored?.brok
    // The personal-read mark is set on the stored record only (markPersonalRead); carried here.
    item.readPersonal = stored?.readPersonal
    item.lastMessageAt = ThreadActivity.lastMessageAt(
      stored: stored?.lastMessageAt, previous: stored?.tail, current: item.tail)
    if let i = conversations.firstIndex(where: { $0.id == conversationID }) {
      conversations[i] = item
    } else if !messages.isEmpty {
      conversations.insert(item, at: 0)
    } else if openThreads.contains(conversationID) {
      openThreadStubs[conversationID] = item
    }
    if !messages.isEmpty { openThreadStubs[conversationID] = nil }
    do {
      try browser.library.save(conversations, to: "sessions/threads.json")
      try browser.library.save(conversationID, to: "sessions/active.json")
      try browser.library.save(messages, to: "sessions/conversation.json")
      return true
    } catch { self.error = error.localizedDescription; return false }
  }
}
