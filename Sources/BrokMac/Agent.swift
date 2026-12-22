import Foundation
import BrokKit
import BrokHarness
import SwiftUI

@MainActor final class AgentModel: ObservableObject {
  /// Why a dispatch cannot go yet: Brok is still choosing where the last message goes. The
  /// task view shows it (and `--ui-task-held --ui-task-idle` draws it).
  static let choosingWords = "Brok is choosing where to send this. Try again in a moment."
  @Published var provider: Provider = .brok
  @Published var mode: TaskMode = .auto {
    didSet {
      // An approval for the user's sign-ins covers a research task in this thread only.
      if oldValue == .research && mode != .research {
        WebTaskGrant.shared.revoke(thread: conversationID)
      }
    }
  }
  @Published var model = ""
  @Published var effort = "medium"
  static let taskDefaultKey = "brok.taskDefault"
  /// The engine a new chat starts on (Settings › Engines & models › New chats start with); a chat's own pick never
  /// changes it.
  @Published var taskDefault = RoutedChoice(provider: .codex, model: "", effort: "medium") {
    didSet { Self.saveTaskDefault(taskDefault) }
  }
  /// How much the next run may do without stopping (Supervised by default; per thread).
  @Published var permission: RunPermissionMode = .supervised
  /// What the user is writing in the task composer. Kept on `composerDraft`, so a keystroke
  /// redraws the composer, not every view that follows this model.
  var draft: String {
    get { composerDraft.text }
    set {
      let oldValue = composerDraft.text
      composerDraft.text = newValue
      // The first keystroke starts the router's helper, so a send does not wait for it.
      if oldValue.isEmpty && !newValue.isEmpty && !newValue.hasPrefix("/") { prewarmHelper() }
    }
  }
  /// The draft, observed on its own (`Observing`) by the views that read its words.
  let composerDraft = ComposerDraft()
  @Published var messages: [AgentMessage] = []
  @Published var running = false
  /// Threads that have a tab (sidebar or band), in opening order. A thread joins when it is
  /// first shown, with or without messages, and leaves with its ×. The agent still works on
  /// one thread at a time (`conversationID`); the others wait as tabs.
  /// ponytail: not persisted across launches; add to sessions/ if restoring matters.
  @Published var openThreads: [String] = []
  /// Open threads with no messages yet (a project just selected, say) are never saved to
  /// History; this keeps enough of each to show its tab and come back to it.
  @Published var openThreadStubs: [String: Conversation] = [:]
  func openThreadItem(_ id: String) -> Conversation? {
    conversations.first { $0.id == id } ?? openThreadStubs[id]
  }
  func showThreadTab(_ id: String) {
    // Brok's own chats and the tasks it started live in the Brok surface, never in a tab.
    guard !isBrokThread(id) else { return }
    if !openThreads.contains(id) { openThreads.append(id) }
  }
  /// × on a task tab: drop the tab and move to the newest other open task or back to the page.
  /// The task keeps working in the hub (as `sendAsNewThread` already allows); its chat stays in
  /// History. Only a linked chat's reply streaming from another app cannot carry on without the
  /// tab, so that one case asks first.
  func closeThreadTab(_ id: String) {
    if linked.replyThread == id {
      guard Self.confirmCloseLinkedReply() else { return }
      linked.stopReply()
    }
    openThreads.removeAll { $0 == id }
    openThreadStubs[id] = nil
    guard id == conversationID else { return }
    if let next = openThreads.last, let item = openThreadItem(next) {
      openConversation(item)
    } else {
      clear()
      if browser?.section == ShellSection.thread {
        browser?.section = ShellSection.brok
      }
    }
  }
  /// “Close this chat? Its reply in progress stops.” Checks and previews never ask.
  private static func confirmCloseLinkedReply() -> Bool {
    if RunMode.automated { return true }
    let alert = NSAlert()
    alert.messageText = "Close this chat?"
    alert.informativeText = "Its reply in progress stops."
    alert.addButton(withTitle: "Close")
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
  }
  @Published var status = "Ready when you are"
  /// Project edits start from the user's last choice. Clicks and typing start off, and a
  /// value stored as on is reset once (ActionClickDefault). A new or cleared thread uses that.
  @Published var allowActions = AgentModel.remembered(.actions)
  @Published var allowProjectEdits = AgentModel.remembered(.edits)
  /// Mac actions in any mode, not only Anywhere (Task options, or the task panel's switch).
  @Published var allowMacActions = AgentModel.remembered(.mac)
  enum AccessToggle: String {
    case actions = "brok.allowActions", edits = "brok.allowProjectEdits", mac = "brok.allowMacActions"
  }
  /// Clicks and typing are off until the user turns them on. Project edits stay on until the
  /// user turns them off. Mac actions outside Anywhere mode are off until the user turns them on.
  /// All three are kept in GateSettings; while it cannot be read, each is off.
  static func remembered(_ toggle: AccessToggle) -> Bool {
    if toggle == .actions { return ActionClickDefault.apply().value }
    return GateSettings.shared.object(forKey: toggle.rawValue) as? Bool ?? (toggle != .mac && !GateSettings.shared.unreadable)
  }
  static func remember(_ toggle: AccessToggle, _ on: Bool) {
    GateSettings.shared.set(on, forKey: toggle.rawValue)
  }
  @Published var projectID: String?
  /// A project task that also works on the tab in view, as "This page" does (per thread).
  @Published var includePage = false
  /// A new task works in its own git worktree (TaskWorktree), chosen before its first message.
  @Published var useWorktree = false
  /// The thread's worktree once made: its turns work there instead of the project folder.
  @Published var worktree: String?
  /// The current tab rides along with this thread's project.
  var pageInProject: Bool { mode == .project && includePage }
  @Published var available: [Provider: String] = [:]
  @Published var auth: [Provider: String] = [:]
  @Published var error: String?
  @Published var outcomeSummary: TurnSummary?
  @Published var conversations: [Conversation] = []
  @Published var conversationID = UUID().uuidString {
    didSet {
      // Context chips belong to the thread they were attached in.
      if oldValue != conversationID {
        ComposerContext.shared.switchThread(from: oldValue, to: conversationID)
      }
    }
  }
  @Published var autoRouting = false
  /// This thread's harness before Auto moved it to another one (RoutedChoice).
  var routedFrom: RoutedChoice?
  var dispatchingRoute = false
  /// True while `dispatch` has another thread swapped in: nothing may defer work to "the
  /// selected thread", which is about to change back.
  var swapping = false
  /// The selected thread is one of Brok's own chats (`Conversation.brok`), carried through
  /// every save so the flag never drops when the record is rebuilt.
  var brokChat = false
  /// Brok started after the launch restored the selected thread, so the ids it knows (an older
  /// chat whose scope lost Brok's mark) were not there yet: the flag is read again. It only
  /// ever turns on here.
  func recheckBrokChat() {
    guard !brokChat, let item = conversations.first(where: { $0.id == conversationID }) else { return }
    brokChat = isBrokChat(item)
  }
  let transcriptUpdates = TranscriptUpdates()
  struct RunMirror: Equatable {
    var id: String
    var revision: UInt64
    var phase: String
    var session: String?
    @MainActor init(_ run: AgentRun) {
      id = run.id
      revision = run.transcriptRevision
      phase = run.phase
      session = run.remoteID
    }
  }
  var pendingMirror: RunMirror?
  @Published var routeChoices: [String] = []
  var remoteID: String?
  var nativeSessionID: String? { remoteID }
  var sessionScope = ""
  var structured = StructuredAgent()
  var routing: Task<Void, Never>?
  /// Starting another draft must not cancel an accepted request still choosing its destination.
  var choosingDestination: Bool { routing != nil || swapping }
  /// Every run, including runs in threads that are not selected. This model is the selected thread.
  let hub = AgentHub()
  /// Queued messages, offline tasks, remembered access and thread actions (ComposerFlow.swift).
  lazy var flow = ComposerFlow(agent: self)
  /// The other app's chat this thread follows, and the watch on it (LinkedSessions.swift).
  @Published var link: SessionLink?
  lazy var linked = LinkedSessionMonitor(agent: self)
  /// A thread that shows another app's chat (or one imported from it) takes the scope of its
  /// first Brok turn and keeps the native session: that session has no Brok grants to keep
  /// apart. Only on the harness the chat came from; another one cannot resume its id.
  static func adoptScope(_ provider: Provider) -> String { "adopt|" + provider.rawValue }
  /// Brok's browser MCP helper beside the app (or the debug binary), nil when missing.
  nonisolated static var browserHelper: String? {
    let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/brok-browser-mcp")
    let fallback = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
      .appendingPathComponent("brok-browser-mcp")
    let path = FileManager.default.isExecutableFile(atPath: helper.path) ? helper.path : fallback.path
    return FileManager.default.isExecutableFile(atPath: path) ? path : nil
  }
  /// What an engine turn may touch, from the same grant the per-CLI launch reads.
  nonisolated static func engineAccess(
    mode: TaskMode, grant: HarnessGrant, initiator: AgentHistoryRun.Initiator?, folder: URL
  ) -> Access {
    if grant.ownSetup { return .ownSetup(folder: folder) }
    switch mode {
    case .library: return .library(folder)
    case .answer: return .answer
    case .project:
      if initiator == .delegated { return .task(folder: folder) }
      let level: ProjectLevel =
        !grant.mayEdit ? .review : grant.permission == .fullAccess ? .full : grant.mayRunCommands ? .commands : .edits
      return .project(folder: folder, level: level)
    case .auto, .anywhere, .research, .page: return .web
    }
  }
  /// The last eight messages written on the same side of the own-setup line (AgentMessage.own).
  nonisolated static func sameSide(_ messages: [AgentMessage], own: Bool) -> [AgentMessage] {
    OwnSetup.sameSide(messages, own: own, side: \.own)
  }
  /// The next Claude Code run of this linked thread goes on in a copy (`--fork-session`).
  var forkLinkedNext = false
  var summaries: [String: TurnSummary] = [:]
  private(set) weak var browser: BrowserModel?
  /// The tab a dispatched `.page` task works in, for the length of its synchronous send (set only
  /// from `DispatchTarget.page`, Brok's host binding).
  var pinnedPageTab: String?
  /// The dispatched delegated task's `DispatchTarget.byPerson`, read by its launch; false otherwise.
  var delegatedByPerson = false
  /// The composer's own words, which only the person types: `FillGuard`'s named sites and payees.
  func personTyped(_ words: String, chips: ComposerContext.Chips? = nil) {
    let page = (chips ?? ComposerContext.shared.current).page.flatMap { URL(string: $0.url)?.host }
    PersonSaid.shared.said(words, site: page, thread: conversationID)
  }
  /// The person's messages of the turn being dispatched (`DispatchTarget.written`), during its
  /// `send` only.
  var writtenMessages: [AgentMessage]?
  /// The dispatched seat's packet (`DispatchTarget.packet`), during its `send` only.
  var dispatchedPacket: TurnPrompt.Embedded?
  var dispatchedKeepNativeTools = false
  private let providerDiscoveryEnabled: Bool
  /// The chats file of the Library at `root`, started at launch before anything else reads it.
  static var launchThreads: (root: URL, chats: BackgroundRead<[Conversation]>)?
  static func readThreadsEarly(root: URL) {
    let file = root.appendingPathComponent("sessions/threads.json")
    launchThreads = (root, BackgroundRead { Library.load([Conversation].self, at: file) })
  }
  init(browser: BrowserModel, discoverProviders: Bool = true) {
    self.browser = browser
    providerDiscoveryEnabled = discoverProviders
    hub.browser = browser
    if !RunMode.checking {
      let peers = hub.peers, host = AppPeerHost(browser: browser, engines: hub.engines)
      Task { await peers.use(host: host) }
    }
    hub.onTranscript = { [weak self] in self?.runChanged($0) }
    hub.onSession = { [weak self] in self?.runChanged($0, persist: true) }
    hub.onEnd = { [weak self] in self?.runEnded($0) }
    hub.onSummary = { [weak self] in self?.runSummarized($0) }
    // A notification click opens that chat where it lives (BrokRouter), never the old thread route.
    // The window comes forward (and out of the Dock) so the chat is seen.
    TaskNotifications.shared.open = {
      BrokRouter.open(threadID: $0)
      BrokRouter.bringWindowForward?()
    }
    TaskNotifications.shared.install()
    messages = browser.library.load([AgentMessage].self, from: "sessions/conversation.json") ?? []
    // At launch the chats file was being decoded on another thread since before the browser
    // was made (`launchThreads`); a later model, in checks, reads it here.
    if let read = Self.launchThreads, read.root == browser.library.root {
      conversations = read.chats.value ?? []
    } else {
      conversations = browser.library.load([Conversation].self, from: "sessions/threads.json") ?? []
    }
    Self.launchThreads = nil
    // A default on an app Brok no longer has is replaced like a missing one. Read before the
    // open chat is restored, which falls back to it when the chat's own app is gone.
    let savedDefault: RoutedChoice? = UserDefaults.standard.data(forKey: Self.taskDefaultKey)
      .flatMap { try? JSONDecoder().decode(RoutedChoice.self, from: $0) }
      .flatMap { Provider.allCases.contains($0.provider) ? $0 : nil }
    if let savedDefault { taskDefault = savedDefault }
    if let id = browser.library.load(String.self, from: "sessions/active.json"),
      let saved = conversations.first(where: { $0.id == id })
    {
      restore(saved)
    }
    // Before there was a separate default, the selected chat's engine was it: keep that one.
    if savedDefault == nil {
      taskDefault = RoutedChoice(provider: provider, model: model, effort: effort)
      Self.saveTaskDefault(taskDefault)
    }
    HarnessRegistry.shared.configure(library: browser.library)
    ProviderStore.shared.configure(library: browser.library)
    SessionHistoryStore.shared.configure(library: browser.library) { [weak browser] in browser?.projects.map(\.path) ?? [] }
    hub.helper = { [weak self] in
      guard let self, let executable = self.helperExecutable else { return nil }
      return (self.helperProvider, executable, self.helperModel)
    }
    discover()
    flow.start(browser: browser)
    WorkflowGaps.start(agent: self, browser: browser)
  }
  func discover() {
    let registry = HarnessRegistry.shared
    guard providerDiscoveryEnabled else {
      registry.probesEnabled = false
      return
    }
    registry.onChange = { [weak self] in self?.syncHarnesses() }
    registry.onModelsListed = { [weak self] provider, arrived in self?.modelsListed(provider, arrived: arrived) }
    for p in registry.enabledProviders where auth[p] == nil { auth[p] = "Checking sign-in…" }
    registry.start()
    registry.refreshIfStale()
  }
  /// Mirrors the registry's snapshots into `available` and `auth` (used across the app).
  /// Checks substitute a fake CLI; the registry's later refreshes leave it in place.
  var pinned: Set<Provider> = []
  func pin(_ provider: Provider, executable: String) {
    pinned.insert(provider)
    available[provider] = executable
  }
  /// Brok can think with this AI app: it is found on this Mac. The sign-in probe never blocks
  /// on its own (it is a guess, and a working app can probe badly); it counts only while Brok's
  /// Connect installs or signs in this app, so a message sent then waits for that sign-in rather
  /// than fail (`BrokConnect.releasesHeld`).
  func canThink(_ p: Provider) -> Bool {
    if p == provider, ProviderStore.shared.directConnection(p.driver, model: model) != nil { return true }
    // The built-in model can always answer here; its first turn downloads and starts it.
    if p == .brok, Self.builtInUsable { return true }
    guard available[p] != nil else { return false }
    if pinned.contains(p) { return true }
    // Signed out, by its last check or its own answer (HarnessRegistry.markSignedOut), in every
    // harness: a message waits for the sign-in (BrokConnect) rather than fail.
    let snapshot = HarnessRegistry.shared.snapshot(p)
    if snapshot?.signedIn == false || snapshot?.antigravityAccountOnly == true { return false }
    // Still too old for Brok after its automatic update: every request would be refused. A
    // message waits instead, and Connect updates the app (BrokConnect) before it goes. While
    // that update runs, a send waits for it (`send`).
    if let driver = p.driver, HarnessRegistry.shared.stuckBelowFloor(driver) { return false }
    // Just installed here and not signed in yet (“Other AI apps…” has no Connect flow): wait,
    // unless the app now reports a sign-in made some other way.
    if let driver = p.driver, HarnessActions.shared.needsSignIn.contains(driver),
      HarnessRegistry.shared.snapshot(p)?.signedIn != true { return false }
    let connect = BrokConnect.shared
    if let flow = connect.flow, p.driver == flow.driver { return connect.releasesHeld }
    return true
  }
  func syncHarnesses() {
    let registry = HarnessRegistry.shared
    for p in Provider.allCases where !pinned.contains(p) {
      available[p] = registry.executable(p)
      guard let s = registry.snapshot(p) else { continue }
      if !s.enabled {
        auth[p] = s.installed ? "Detected · Enable in Settings" : "Off"
      } else if !s.installed {
        auth[p] = s.checkedAt == nil ? "Checking sign-in…" : "CLI not installed"
      } else if s.signedIn == true {
        auth[p] = "Signed in"
      } else if s.signedIn == false {
        auth[p] = "Not signed in. Sign in from Settings › Engines & models."
      } else {
        auth[p] = s.checkedAt == nil ? "Checking sign-in…" : "Installed"
      }
    }
  }
  /// A non-secret preference, kept in user defaults beside the starred models. Checks, previews
  /// and stress runs never write the person's defaults; the in-memory `taskDefault` still drives
  /// `clear()`.
  private static func saveTaskDefault(_ choice: RoutedChoice) {
    guard !RunMode.automated && !RunMode.stress else { return }
    if let data = try? JSONEncoder().encode(choice) { UserDefaults.standard.set(data, forKey: taskDefaultKey) }
  }
  /// New models keep their New badge in the picker; discovery never interrupts with a toast.
  func modelsListed(_ provider: Provider, arrived: [HarnessModel]) {}
  /// Picks a model, keeping the effort when the model offers it.
  func choose(_ provider: Provider, _ chosen: HarnessModel) {
    effort = Self.effort(for: chosen, keeping: effort, sameProvider: self.provider == provider)
    self.provider = provider
    model = chosen.id
  }
  /// The effort a newly picked model runs at: the current one on the same harness when the model
  /// offers it, else the model's default.
  static func effort(for chosen: HarnessModel, keeping current: String, sameProvider: Bool) -> String {
    let effort = sameProvider ? current : chosen.option("effort")?.defaultValue ?? current
    guard let levels = chosen.option("effort")?.choices.map(\.id), !levels.isEmpty, !levels.contains(effort) else { return effort }
    return chosen.option("effort")?.defaultValue ?? levels[0]
  }
  /// The harness for helper requests: the selected one when it can answer them, then Brok
  /// Native, then any other that can. Brok Native and OpenCode helpers keep the selected model
  /// and never fall back to another provider's quota (nor stand in without a model).
  var helperProvider: Provider {
    if provider.driver == .brok || provider.driver == .opencode { return provider }
    if available[provider] != nil, StructuredAgent.offered(provider) { return provider }
    return [Provider.brok].first(where: helperReady)
      ?? Provider.allCases.first { $0.driver != .opencode && helperReady($0) && StructuredAgent.offered($0) }
      ?? .brok
  }
  /// Installed and not known to be signed out: a fallback helper never starts a CLI that cannot answer.
  private func helperReady(_ provider: Provider) -> Bool {
    available[provider] != nil && HarnessRegistry.shared.snapshot(provider)?.signedIn != false
  }
  /// Starts the helper the router and the turn judge will use. No model call.
  func prewarmHelper() {
    StructuredAgent.prewarm(helperProvider, executable: helperExecutable, model: helperModel)
  }
  var helperExecutable: String? {
    let helper = helperProvider
    return helper == provider || helperReady(helper) ? available[helper] : nil
  }
  /// The thread's model only applies when the helper is the selected harness.
  var helperModel: String { helperProvider == provider ? model : "" }
  /// One bounded no-tool request on the helper harness, for Relay's learning. Redacted here so
  /// every driver path is covered, not only the ones StructuredAgent redacts itself.
  func helperRequest(_ prompt: String) async throws -> String {
    guard let executable = helperExecutable else { throw BrokError.invalid("No agent is ready to answer.") }
    return try await structured.run(
      executable: executable, provider: helperProvider, model: helperModel, prompt: AgentPrivacy.redact(prompt))
  }
  nonisolated static func locate(_ name: String) -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let paths =
      (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + [
        "/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.bun/bin",
        home + "/.volta/bin", home + "/.npm-global/bin", home + "/Library/pnpm",
      ] + BundledCLI.folders(home: home)
    return paths.map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
  }
}

/// The personal-read mark of a chat (Conversation.readPersonal), set and cleared on the stored
/// record itself so no rebuilt or stale copy can drop it.
extension AgentModel {
  /// `thread`'s session took in the person's mail, messages or Mac apps. It never clears: a new
  /// chat starts unmarked. False when the chat is not found or the mark could not be saved (it
  /// stays set in memory), so the caller can fail closed.
  @discardableResult func markPersonalRead(thread: String) -> Bool {
    guard let i = conversations.firstIndex(where: { $0.id == thread }) else { return false }
    guard conversations[i].readPersonal != true else { return true }
    conversations[i].readPersonal = true
    guard let browser else { return false }
    do { try browser.library.save(conversations, to: "sessions/threads.json") } catch {
      self.error = error.localizedDescription
      return false
    }
    return true
  }
  func readsPersonal(thread: String) -> Bool { conversations.first { $0.id == thread }?.readPersonal == true }
  /// The mark a copy of `original` starts with: its own, or the one it inherits as a task a
  /// marked Brok chat started (BrowserModel.readPersonal(task:)). Nil when it has neither.
  func inheritedPersonal(_ original: Conversation?) -> Bool? {
    guard let original else { return nil }
    if original.readPersonal == true { return true }
    // The chat that started it: the one on screen, or another assistant's while its routine ran.
    guard let relay = RelayOrchestrator.shared, relay.isChild(original.id), relay.parentChatMarked(original.id)
    else { return nil }
    return true
  }
}

/// Brok's own chats and the tasks it started never show as task tabs or in chat lists; they
/// live in the Brok surface (BrokRouter).
extension AgentModel {
  /// One of Brok's own chats: the persisted flag, else BrokChat's fallbacks.
  func isBrokChat(_ item: Conversation) -> Bool {
    BrokChat.isBrok(flag: item.brok, scope: item.scope, id: item.id,
                        known: RelayOrchestrator.shared?.knownThreadIDs ?? [])
  }
  /// A task Brok started (its child runs).
  func isBrokTask(_ id: String) -> Bool { RelayOrchestrator.shared?.isChild(id) == true }
  /// Brok's chat or task, by id (and its saved record, when the caller has it).
  func isBrokThread(_ id: String, item: Conversation? = nil) -> Bool {
    if isBrokTask(id) { return true }
    if let item = item ?? openThreadItem(id) { return isBrokChat(item) }
    return RelayOrchestrator.shared?.knownThreadIDs.contains(id) == true
  }
  /// One of Brok's own chats, by id (its saved record when there is one, else the ids it knows).
  func isBrokChatID(_ id: String) -> Bool {
    if let item = openThreadItem(id) { return isBrokChat(item) }
    return RelayOrchestrator.shared?.knownThreadIDs.contains(id) == true
  }
  /// The chats every list shows: never Brok's own.
  var listedConversations: [Conversation] { conversations.filter { !isBrokChat($0) } }
}

extension AgentModel {
  /// The thread's worktree when it still sits inside its project: anything else is not used.
  func worktreeFolder(of project: Project?) -> URL? {
    guard let worktree, let project else { return nil }
    let root = URL(fileURLWithPath: project.path).standardizedFileURL.path + "/"
    let url = URL(fileURLWithPath: worktree).standardizedFileURL
    guard url.path.hasPrefix(root), FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else { return nil }
    return url
  }
}
