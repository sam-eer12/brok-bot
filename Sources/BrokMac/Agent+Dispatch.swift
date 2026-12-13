import Foundation
import BrokKit
import BrokHarness
import SwiftUI

/// Starting a turn in a thread the user is not looking at (Relay's delegated runs and its own
/// Main chat). `send` reads the selected thread's state, so `dispatch` swaps the target thread in,
/// sends, and swaps the user's thread back, all in one main-actor turn: SwiftUI never draws the
/// swapped state, and the user's draft, chips, grants and linked-chat watch are untouched.
extension AgentModel {
  /// Everything `send` reads or writes for the selected thread.
  private struct ThreadState {
    var conversationID: String
    var messages: [AgentMessage]
    var provider: Provider
    var mode: TaskMode
    var model: String
    var effort: String
    var permission: RunPermissionMode
    var draft: String
    var projectID: String?
    var includePage: Bool
    var remoteID: String?
    var sessionScope: String
    var link: SessionLink?
    var routedFrom: RoutedChoice?
    var forkLinkedNext: Bool
    var autoRouting: Bool
    var routeChoices: [String]
    var allowActions: Bool
    var allowProjectEdits: Bool
    var allowMacActions: Bool
    var error: String?
    var status: String
    var outcomeSummary: TurnSummary?
    var planMode: Bool
    var brok: Bool
  }
  private var threadState: ThreadState {
    ThreadState(
      conversationID: conversationID, messages: messages, provider: provider, mode: mode, model: model, effort: effort,
      permission: permission, draft: draft, projectID: projectID, includePage: includePage, remoteID: remoteID,
      sessionScope: sessionScope, link: link, routedFrom: routedFrom, forkLinkedNext: forkLinkedNext,
      autoRouting: autoRouting, routeChoices: routeChoices, allowActions: allowActions,
      allowProjectEdits: allowProjectEdits, allowMacActions: allowMacActions, error: error, status: status,
      outcomeSummary: outcomeSummary, planMode: ComposerContext.shared.planMode, brok: brokChat)
  }
  private func apply(_ s: ThreadState) {
    transcriptUpdates.cancel()
    pendingMirror = nil
    // The id first: `mode`'s observer revokes a sign-in grant of the thread it leaves.
    conversationID = s.conversationID
    messages = s.messages
    provider = s.provider
    mode = s.mode
    model = s.model
    effort = s.effort
    permission = s.permission
    draft = s.draft
    projectID = s.projectID
    includePage = s.includePage
    remoteID = s.remoteID
    sessionScope = s.sessionScope
    link = s.link
    routedFrom = s.routedFrom
    forkLinkedNext = s.forkLinkedNext
    autoRouting = s.autoRouting
    routeChoices = s.routeChoices
    allowActions = s.allowActions
    allowProjectEdits = s.allowProjectEdits
    allowMacActions = s.allowMacActions
    error = s.error
    status = s.status
    outcomeSummary = s.outcomeSummary
    ComposerContext.shared.planMode = s.planMode
    brokChat = s.brok
  }
  /// What a dispatched turn runs as.
  struct DispatchTarget {
    /// The person's own messages as Brok's chat already shows them: each gets its own bubble
    /// when the prompt carries several. Nil builds one from the prompt.
    var written: [AgentMessage]? = nil
    var mode: TaskMode
    var provider: Provider
    var model = ""
    var effort = "medium"
    var projectID: String?
    var actions = true
    var edits = false
    var mac = false
    var permission: RunPermissionMode = .supervised
    var relay = false
    /// Untrusted data riding with Brok's message (recent browsing, a pointed element).
    var attached: [BrokAttachment] = []
    /// What set this run in motion; nil when the user did.
    var initiator: AgentHistoryRun.Initiator?
    /// A delegated task started in the person's own turn (`RelayOrchestrator.startedByPerson`, taken
    /// when it was approved): the same fact its steps stand on (`Child.byPerson`), so it launches at
    /// Allow all. False launches at the chosen level.
    var byPerson = false
    /// The user's tab a `.page` task works in. Set only by Brok's host binding (the tab the
    /// user's own message carried, after Work here); never from tool arguments.
    var page: BrokPage? = nil
    /// Rechecked after provider preparation, before the capability is granted.
    var pageIsCurrent: (() -> Bool)? = nil
    /// A seat's hand-off packet, carried by its first turn beside the prompt (`TurnPrompt.packet`).
    var packet: TurnPrompt.Embedded? = nil
    var keepNativeTools = false
  }
  /// The tab a page task reads and acts in: the pinned one while dispatch sends, else the active.
  var pageTab: BrowserTab? {
    guard let pinnedPageTab else { return browser?.active }
    return browser?.tabs.first { $0.id == pinnedPageTab }
  }
  /// Starts `prompt` in thread `threadID` (a new thread when nil, or when no such thread is saved
  /// yet and `create` is set) and returns the thread id. Throws what `send` refused with.
  /// Asynchronous only before the swap: it first settles what `send` would otherwise wait for.
  func dispatch(_ prompt: String, into threadID: String?, create: Bool = false, as target: DispatchTarget) async throws -> String {
    guard target.mode != .auto, target.mode != .library, target.mode != .page || target.page != nil else {
      throw BrokError.invalid("Brok cannot start that kind of task.")
    }
    // A page task keeps the approved site as well as the tab: preparation can suspend while
    // the user navigates or stops the parent turn. Validate again immediately before the swap.
    func validatePage() throws {
      guard target.mode == .page else { return }
      guard let page = target.page, !page.isPrivate,
        let tab = browser?.tabs.first(where: { $0.id == page.tabID }), !tab.privateMode, !tab.hiddenFromAgents,
        let site = CurrentPageContext.host(page.url), CurrentPageContext.host(tab.address) == site,
        target.pageIsCurrent?() != false
      else { throw BrokError.invalid("The approved tab or site changed. Ask again from the page you want to use.") }
    }
    try validatePage()
    var target = target
    var directTarget = ProviderStore.shared.directConnection(target.provider.driver, model: target.model)
    // The built-in model, picked, needs no AI app, so none stands in for it: before its server is
    // up it has no connection yet, and a stand-in here took its turn to another app's default
    // model (Claude Code's), unasked. It gets ready below instead.
    let builtInPicked = Self.keepsBuiltIn(
      target.provider, target.model, usable: BuiltInModel.model(target.model).map(Self.builtInUsable) == true)
    if directTarget == nil, !builtInPicked, let standIn = standIn(for: target.provider, target.mode, edits: target.mode == .project && target.edits, relay: target.relay) {
      let models = HarnessRegistry.shared.models(standIn)
      let chosen = models.first(where: \.isDefault) ?? models.first
      target.provider = standIn
      target.model = chosen?.id ?? ""
      if let chosen { target.effort = Self.effort(for: chosen, keeping: target.effort, sameProvider: false) }
    }
    if directTarget == nil, HarnessRegistry.shared.executable(target.provider) == nil, available[target.provider] == nil,
      Self.builtInUsable
    {
      target.provider = .brok
      target.model = BuiltInModel.modelID
    }
    if target.provider == .brok, let builtIn = BuiltInModel.model(target.model) {
      guard await BuiltInModelHost.shared.ensure(builtIn) else {
        throw BrokError.invalid(Self.builtInFailure)
      }
      directTarget = ProviderStore.shared.directConnection(target.provider.driver, model: target.model)
    }
    guard let executable = directTarget == nil ? (available[target.provider] ?? HarnessRegistry.shared.executable(target.provider)) : Bundle.main.executableURL?.path else {
      throw BrokError.invalid(ConnectNeed.noAIApp)
    }
    // Signed out: nothing starts. Brok's chat shows a card to sign in (ConnectNeed.aiApp).
    if directTarget == nil, !pinned.contains(target.provider), HarnessRegistry.shared.snapshot(target.provider)?.signedIn == false {
      RelayOrchestrator.shared?.needsRepair(
        "signed-out-\(target.provider.name)",
        "\(target.provider.name) is signed out or its key was rejected, so work sent to it can't start. Fix: sign in to \(target.provider.name) again.")
      throw BrokError.invalid(ConnectNeed.signedOut(target.provider))
    }
    if directTarget == nil, available[target.provider] == nil { available[target.provider] = executable }
    if target.provider == .codex, !CodexAppServerProbe.settled(executable) {
      _ = await CodexAppServerProbe.probe(executable)
    }
    // A harness below its floor updates itself inside `send`; settle that here, before the
    // swap, so the deferred send can never land the delegated prompt in the user's own
    // thread — dispatch would already have restored it by the time the update finished.
    if let driver = target.provider.driver, let update = HarnessRegistry.shared.autoUpdate(driver) {
      status = "Updating \(target.provider.name)…"
      await update.value
      syncHarnesses()
    }
    // Everything below runs without suspension.
    try validatePage()
    guard routing == nil, !swapping else { throw BrokError.invalid(Self.choosingWords) }
    if let threadID, hub.run(for: threadID) != nil {
      throw BrokError.invalid("That thread is still working. Wait for it or stop it first.")
    }
    let saved = conversations.first { $0.id == threadID }
    if threadID != nil && saved == nil && !create { throw BrokError.invalid("No such thread.") }
    let user = threadState
    swapping = true
    defer { swapping = false }
    var state = user
    state.conversationID = threadID ?? UUID().uuidString
    state.messages = saved?.messages ?? []
    state.remoteID = saved?.remoteID
    state.sessionScope = saved?.scope ?? ""
    state.link = nil
    state.routedFrom = nil
    state.forkLinkedNext = false
    state.autoRouting = false
    state.routeChoices = []
    state.draft = ""
    state.error = nil
    state.outcomeSummary = nil
    state.planMode = false
    state.provider = target.provider
    state.model = target.model
    state.effort = target.effort
    state.mode = target.mode
    state.projectID = target.projectID
    state.includePage = false
    state.permission = target.permission
    // Brok's turns mark their chat before the save below; a chat once Brok's stays Brok's.
    state.brok = target.relay || saved?.brok == true
    state.allowActions = target.actions
    state.allowProjectEdits = target.edits
    state.allowMacActions = target.mac
    apply(state)
    // `running` describes the user's thread; the swapped-in one has no run (checked above).
    running = false
    pinnedPageTab = target.mode == .page ? target.page?.tabID : nil
    delegatedByPerson = target.byPerson
    // Documents and pictures attached in Brok's chat ride as chips: staged into the turn's folder.
    // Only its documents may be uploaded, and their text is in the turn's untrusted block.
    let documents = ComposerContext.Chips(
      pictures: target.attached.compactMap(\.picture), documents: target.attached.compactMap(\.document))
    writtenMessages = target.written
    dispatchedPacket = target.packet
    dispatchedKeepNativeTools = target.keepNativeTools
    defer {
      writtenMessages = nil
      dispatchedPacket = nil
      dispatchedKeepNativeTools = false
    }
    send(prompt, chips: documents, plan: false, waitedForCodex: true, waitedForRegistry: true, linkChecked: true, relay: target.relay, initiator: target.initiator, attached: target.attached)
    pinnedPageTab = nil
    delegatedByPerson = false
    let startedRun = hub.run(for: conversationID)
    let started = startedRun != nil
    let refusal = error
    let id = conversationID
    if started, target.byPerson, let parent = RelayOrchestrator.shared?.threadID { PersonSaid.shared.inherit(id, from: parent) }
    // The started thread is saved like any other, so it shows in the sidebar's threads.
    if started { saveConversation() }
    apply(user)
    if started {
      // saveConversation pointed the active thread at the dispatched one; point it back.
      try? browser?.library.save(conversationID, to: "sessions/active.json")
    }
    syncSelection()
    // A turn that never started staged nothing: its waiting document files go now.
    guard started else { ComposerContext.release(documents); throw BrokError.invalid(refusal ?? "The task did not start.") }
    // An engine refuses after `send` returned (signed out, too old, busy): that is this dispatch's failure.
    if let startedRun, let refused = await hub.started(startedRun) { throw BrokError.invalid(refused) }
    return id
  }
}
