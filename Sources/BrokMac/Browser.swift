import Network
import os
import BrokKit
import BrokHarness
import SwiftUI
import WebKit

@MainActor final class BrowserModel: ObservableObject {
  @Published var tabs: [BrowserTab] = []
  @Published var recentlyClosed: [String] = []
  @Published var selected: String? {
    didSet {
      // The idle time of a tab starts when the user leaves it, not when they opened it.
      if oldValue != selected { tabs.first { $0.id == oldValue }?.lastActive = Date() }
      active?.wake()
    }
  }
  /// A new window, or a launch with nothing to restore, opens on Brok full.
  @Published var section = ShellSection.brok {
    didSet {
      // The tab in view is in use only while the browser shows. On Start, History, Projects
      // or a thread its page is off screen: its idle time starts, and it loads again on return.
      guard oldValue != section else { return }
      if section == ShellSection.browser { active?.wake() } else if oldValue == ShellSection.browser { active?.lastActive = Date() }
    }
  }
  /// Saved history read so far: launch reads the newest `Library.launchHistoryDays` off the main
  /// thread; older days, imported history included, come in once something needs them
  /// (`loadAllVisits`).
  @Published var visits: [Visit] = []
  /// True once `visits` holds every saved day.
  private(set) var allVisitsLoaded = false
  private var recentLoad: Task<Void, Never>?
  private var fullLoad: Task<Void, Never>?
  /// Counts clears of history; a read that overlapped one is made again, so nothing cleared returns.
  var historyClears = 0
  @Published var marks: [Mark] = []
  @Published var projects: [Project] = []
  @Published var notice: String?
  @Published var tasks: [String: BrowserTask] = [:]
  /// Tabs the person handed back at a verification check, by chat. The chat's next run takes its
  /// tab just before its agent starts (AgentHub.continuePreparedStart).
  @Published var handBacks: [String: BrowserTab] = [:]
  @Published var timelines: [String: DayTimeline] = [:]
  /// Notes saved by earlier versions; routing still reads them. Nothing writes new ones.
  @Published var projectNotes: [String: ProjectNote] = [:]
  /// What each saved folder looks like on disk (ProjectShelf.swift); drives "Other folders".
  @Published var projectKinds: [String: ProjectCandidateKind] = [:]
  var kindsTask: Task<Void, Never>?
  @Published var intelligenceJobs = Set<AgentFeature>()
  var intelligenceTasks: [AgentFeature: Task<Void, Never>] = [:]
  var lifecycle: Task<Void, Never>?
  var memoryPressure: DispatchSourceMemoryPressure?
  /// One pass over the tabs at a time; a request that comes during a pass runs after it.
  var sleepPassRunning = false
  var sleepPassWaiting: TimeInterval?
  weak var intelligenceAgent: AgentModel?
  var timelineDebounce: Task<Void, Never>?
  /// Read by checks and benches only, so a tool call does not redraw every view of the browser.
  var toolAudit: [String] = []
  /// Each task's line of socket calls while one runs or waits (ToolGate); removed when idle.
  var toolGates: [String: ToolGate] = [:]
  /// Tabs agents open, grouped by run, with per-run steps and outcomes (AgentTabs.swift).
  let agentTabs = AgentTabBoard()
  let secureCards = SecureCards()
  let takeoverCards = TakeoverCards()
  @Published var showAgent = false
  @Published var requestedSettingsSection: String?
  /// Settings in view: it opens in the main window like a tab (`ShellSection.settings`), and
  /// closing it returns to what showed before. Any other navigation (a tab, Brok, a task) leaves
  /// it by setting `section`, as leaving any other view does.
  var showSettings: Bool {
    get { section == ShellSection.settings }
    set {
      if newValue {
        guard section != ShellSection.settings else { return }
        // From the Marketplace, Settings takes over where the Marketplace would go back to, so
        // the two never send each other back and forth.
        sectionBeforeSettings = section == ShellSection.marketplace ? sectionBeforeMarketplace : section
        section = ShellSection.settings
      } else if section == ShellSection.settings {
        section = sectionBeforeSettings
      }
    }
  }
  /// What showed before Settings opened, so closing it goes back there.
  private var sectionBeforeSettings = ShellSection.brok
  /// The Marketplace in view (`ShellSection.marketplace`): apps, teams and plugins, open in the
  /// main window like Settings. Opened from the sidebar, the rail and Add app in the message box's
  /// +; closing returns to what showed before.
  var showMarketplace: Bool {
    get { section == ShellSection.marketplace }
    set {
      if newValue {
        guard section != ShellSection.marketplace else { return }
        // From Settings, the same: the Marketplace goes back where Settings would have. Opened
        // from anywhere but Settings, it starts on Apps; back from Settings it keeps its page.
        if section == ShellSection.settings {
          sectionBeforeMarketplace = sectionBeforeSettings
        } else {
          sectionBeforeMarketplace = section
          marketplacePlace = .apps
        }
        section = ShellSection.marketplace
      } else if section == ShellSection.marketplace {
        section = sectionBeforeMarketplace
      }
    }
  }
  /// What showed before the Marketplace opened, so closing it goes back there.
  private var sectionBeforeMarketplace = ShellSection.brok
  /// The Marketplace's open page, kept while Settings covers it (Manage in Settings, Composio).
  @Published var marketplacePlace: MarketplacePlace = .apps
  /// The Marketplace on one of its places: where a link that used to open Settings › Connections or
  /// Marketplace › Plugins goes (`SettingsCategory.moved`). The place is set after it opens, which
  /// otherwise starts on Apps.
  func openMarketplace(_ place: MarketplacePlace) {
    showMarketplace = true
    marketplacePlace = place
  }
  @Published var historyEnabled =
    UserDefaults.standard.object(forKey: "brok.history") as? Bool ?? true
  { didSet { UserDefaults.standard.set(historyEnabled, forKey: "brok.history") } }
  let library: Library
  /// The persistent stores of tasks that may use sign-ins, removed once nothing uses them.
  let taskStores: TaskStores
  var behaviorHistory: AgentHistoryStore?
  /// The journal of changing steps (StepJournal). In memory under a preview or a check.
  private(set) lazy var stepJournal = StepJournalStore(
    file: RelayOrchestrator.persists ? library.root.appendingPathComponent(StepJournalStore.path) : nil)
  /// Tasks that took in the person's mail, messages or Mac apps (notePersonalRead). Here, not on
  /// BrowserTask, so a stale `tasks[id] = task` write-back can never drop the mark.
  var personalTasks: Set<String> = []
  /// By task, the sites whose kept sign-in went into its tabs (useKeptSignIn). Such a task never
  /// carries into another turn (AgentModel's warm reuse closes it), and a Sign out ends it
  /// (endTasks(usingKept:)). Here, like `personalTasks`, so no stale write-back drops the mark.
  var keptUsed: [String: Set<String>] = [:]
  /// Tracks consecutive failures per tool name on each task for the 2-strike autonomy pivot circuit breaker.
  var consecutiveToolFailures: [String: (tool: String, count: Int)] = [:]
  let behaviorHistoryPreparation = BehaviorHistoryPreparation()
  @Published var behaviorHistoryPreparing = false
  var behaviorContexts: [String: AgentHistoryRun] = [:]
  /// Threads that took in outside content, oldest first, kept across launches (OutsideContent.swift).
  var outsideThreads: [String] = OutsideThreads.load()
  @Published var behaviorHistoryIssue: String?
  var server: SocketServer?
  let socketDirectory: URL
  var active: BrowserTab? { tabs.first { $0.id == selected } }
  /// A regular tab with no address yet: the start page stands in for its page. A View Source
  /// tab has no address either, but it holds a page; it is the one tab hidden from agents.
  func isNew(_ tab: BrowserTab) -> Bool {
    TabPage.isNew(
      address: tab.address, privateMode: tab.privateMode, owned: tab.owner != nil,
      // A popup can write its page with no address (about:blank); it is not a new tab.
      sourceView: tab.isSourceView || tab.openedByPage)
  }
  /// The tab sharing the content area with the selected one; nil is no split. Resolving
  /// through `tabs` means closing or moving out the companion ends the split on its own.
  @Published var splitCompanionID: String?
  var splitCompanion: BrowserTab? {
    guard let id = splitCompanionID, id != selected else { return nil }
    return tabs.first { $0.id == id }
  }
  /// Moves a tab into the split's right pane, or takes it out again. A split needs two
  /// pages: splitting the only other tab is refused, and a tab shown in the split stops
  /// being the selected one.
  func toggleSplit(_ tab: BrowserTab) {
    if splitCompanionID == tab.id {
      splitCompanionID = nil
      show(tab)
      return
    }
    guard tabs.count >= 2 else { return }
    if selected == tab.id {
      guard let index = tabs.firstIndex(where: { $0.id == tab.id }),
        let other = index > 0
          ? tabs[index - 1]
          : (index + 1 < tabs.count ? tabs[index + 1] : nil)
      else { return }
      show(other)
    }
    splitCompanionID = tab.id
    if section != "browser" { section = "browser" }
  }
  /// Brings a tab into view: its page, or the start page for a new tab.
  func show(_ tab: BrowserTab) {
    selected = tab.id
    section = isNew(tab) ? ShellSection.start : ShellSection.browser
  }
  func rowSelected(_ tab: BrowserTab) -> Bool {
    TabPage.rowSelected(isActive: selected == tab.id, section: section, isNew: isNew(tab))
  }
  /// The start page shows and stands for no tab: then "New tab" is the selected item.
  var startAlone: Bool { TabPage.startAlone(section: section, activeIsNew: active.map(isNew) ?? false) }
  var socketPath: String { socketDirectory.appendingPathComponent("browser.sock").path }
  init(root: URL, prepareHistoryAsynchronously: Bool? = nil) throws {
    library = try Library(root: root)
    taskStores = TaskStores(library: library)
    // Native fixtures keep synchronous setup; the normal app prepares its complete ledger
    // off the UI actor and a task waits for that preparation before it can launch.
    let fixtureHistory = RunMode.automated || RunMode.stress
    let synchronousHistory = prepareHistoryAsynchronously.map { !$0 } ?? fixtureHistory
    if synchronousHistory {
      do {
        let history = try AgentHistoryStore(library: library)
        try history.recoverInterruptedRuns()
        behaviorHistory = history
      } catch {
        behaviorHistoryIssue = "Agent history is incomplete or unreadable. Its files have been preserved."
      }
    }
    library.repairDayKeys()
    // Not in TMPDIR, which task shells may read: every task's capability sits here.
    socketDirectory = AgentFileGuard.runRoot.appendingPathComponent("sr-" + UUID().uuidString.prefix(8))
    try FileManager.default.createDirectory(
      at: socketDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    if synchronousHistory {
      visits = library.visits()
      allVisitsLoaded = true
    }
    marks = library.load([Mark].self, from: "marks/saved.json") ?? []
    projects = library.load([Project].self, from: "projects/projects.json") ?? []
    projectNotes = Dictionary(
      uniqueKeysWithValues: (library.load([ProjectNote].self, from: "projects/notes.json") ?? [])
        .map { ($0.projectID, $0) })
    if synchronousHistory {
      for url
        in (try? FileManager.default.contentsOfDirectory(
          at: root.appendingPathComponent("index/days"), includingPropertiesForKeys: nil)) ?? []
      {
        if let value = library.load(DayTimeline.self, from: "index/days/" + url.lastPathComponent) {
          timelines[url.deletingPathExtension().lastPathComponent] = value
        }
      }
    } else {
      // Today's description only; another day's is read when it shows (`loadTimeline`).
      timelines[Library.day] = library.load(DayTimeline.self, from: "index/days/\(Library.day).json")
    }
    refreshProjectKinds()
    applyRetention()
    if !synchronousHistory {
      let since = Library.dayKey(Library.launchHistoryStart())
      recentLoad = Task { await self.readVisits(from: since) }
      // Old history is indexed for search by meaning once launch has settled, in small batches.
      let root = library.root
      Task.detached(priority: .background) {
        try? await Task.sleep(for: .seconds(30))
        await SemanticSearchService.shared.backfill(library: root)
      }
    }
    startLifecycle()
    // Each connection on its own thread: an agent's helper sends read-only calls side by side
    // (MCP readOnlyHint), and ToolGate puts one task's calls in order (ToolTurns).
    server = try SocketServer(path: socketPath, concurrent: true) { [weak self] request, clock, reply in
      // The caller's wait started at `clock.start`; every ask in this call closes before it ends (SocketCall).
      Task { @MainActor in
        guard let self else {
          reply(["error": "Browser closed"])
          return
        }
        let call = SocketCall(clock: clock)
        let response = await SocketCalls.$current.withValue(call) { () async -> [String: Any] in
          let entry = await self.enterToolTurn(request)
          if case .timedOut = entry { return ["error": ToolGate.timedOut] }
          defer { if case .turn(let turn) = entry { self.leaveToolTurn(turn) } }
          if case .turn(let turn) = entry { call.longCards = await self.longCards(task: turn.task) }
          // The floor's lines are normal results the model reads and routes around (R17).
          let toolName = (request["name"] as? String) ?? ""
          let taskKey: String = {
            if case .turn(let turn) = entry { return turn.task }
            return "default"
          }()
          do {
            let result = try await self.handle(request)
            self.consecutiveToolFailures[taskKey] = nil
            return result
          } catch let blocked as Blocked {
            return ["content": [["type": "text", "text": blocked.text]]]
          } catch let check as ApprovalDoor.CheckFirst {
            return ["content": [["type": "text", "text": check.text]]]
          } catch {
            var message = error.localizedDescription
            if !toolName.isEmpty {
              let prev = self.consecutiveToolFailures[taskKey]
              let count = (prev?.tool == toolName ? (prev?.count ?? 0) : 0) + 1
              self.consecutiveToolFailures[taskKey] = (toolName, count)
              if count >= 2 {
                message += "\n\n[Autonomy circuit breaker: '\(toolName)' failed \(count) times in a row. Stop retrying '\(toolName)' and immediately pivot to a different tool such as local_run (Python/shell script), native Apple connectors (notes_search/notes_read/calendar_list), Brok's built-in background browser, or a parallel worker.]"
              }
            }
            return ["error": message]
          }
        }
        reply(call.reply(response))
      }
    }
    if !synchronousHistory { beginBehaviorHistoryPreparation() }
    // No page uses a task store yet: the ones a crash or a quit left behind go now.
    taskStores.browser = self
    secureCards.browser = self
    takeoverCards.browser = self
    Task { [secureCards] in await Engines.shared.attach(cards: secureCards) }
    agentTabs.onDismiss = { [weak self] in self?.taskStores.release() }
    taskStores.release()
    // The person's clicks and key presses, per tab, for PopupPolicy. Synthetic page events
    // (an agent's clicks) never come through here.
    inputMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
    ) { [weak self] event in
      MainActor.assumeIsolated { self?.noteInput(event) }
      return event
    }
  }
  /// A screenshot a task took, for its chat: the browser task's id and the picture's path in the
  /// library (AgentHub adds it to the run's answer).
  var onTaskPicture: ((_ task: String, _ path: String) -> Void)?
  /// A browser-socket step that was refused, declined or failed: the browser task's id and the
  /// redacted reason (AgentHub marks the run's reply with it).
  var onTaskStepFailed: ((_ task: String, _ reason: String) -> Void)?
  /// A choice Brok made on a task's page by itself (a consent overlay's most private option):
  /// the browser task's id and the line its chat shows as a chip (AgentHub).
  var onTaskChoice: ((_ task: String, _ line: String) -> Void)?
  /// A page a task's call read: the browser task's id and the page's host only, for the source
  /// line under a chart or diagram in the run's reply (AgentHub).
  var onTaskRead: ((_ task: String, _ host: String) -> Void)?
  /// Settings › Privacy › “Cookie and consent banners” (on unless turned off).
  nonisolated static let mostPrivateKey = "brok.consent.mostPrivate"
  /// In GateSettings; unset, or a file that cannot be read, is the most private choice.
  static var mostPrivate: Bool { GateSettings.shared.object(forKey: mostPrivateKey) as? Bool ?? true }
  /// Saves a picture for a chat in the library and returns its path there
  /// ("chat-images/<id>.png"); nil when it cannot be written. ponytail: pictures stay until the
  /// library is cleared; remove them with their thread when that matters.
  func saveChatPicture(_ png: Data) -> String? {
    let name = "chat-images/" + UUID().uuidString + ".png"
    do {
      try FileManager.default.createDirectory(
        at: library.root.appendingPathComponent("chat-images", isDirectory: true), withIntermediateDirectories: true)
      try png.write(to: library.root.appendingPathComponent(name), options: .atomic)
      return name
    } catch { return nil }
  }
  /// A picture the person sent, kept beside the chat's pictures so their bubble can show it.
  /// Any image kind is stored as PNG; nil when it cannot be read or written.
  func keepChatPicture(_ path: String) -> String? {
    guard let image = NSImage(contentsOfFile: path), let tiff = image.tiffRepresentation,
      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
    return saveChatPicture(png)
  }
  private var inputMonitor: Any?
  private func noteInput(_ event: NSEvent) {
    guard let window = event.window, PopupPolicy.counts(keyCode: event.type == .keyDown ? event.keyCode : nil)
    else { return }
    var view: NSView?
    if event.type == .keyDown {
      view = window.firstResponder as? NSView
    } else if let content = window.contentView {
      view = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
    }
    while let current = view, !(current is WKWebView) { view = current.superview }
    guard let web = view as? WKWebView, let tab = tabs.first(where: { $0.web === web }) else { return }
    tab.lastInput = Date()
  }
  /// Tabs serve tasks now and keep no session: an older sessions/browser.json stays on disk,
  /// unread and unchanged.
  func persist() {}
  func persistNow() {}
  /// A web link leaves Brok: your browser opens it, under your own sign-ins.
  func openInDefaultBrowser(_ address: String) {
    do {
      let url = try BrowserPolicy.url(BrowserPolicy.address(address))
      if !NSWorkspace.shared.open(url) { notice = "Could not open \(url.host ?? "that link")." }
    } catch { notice = error.localizedDescription }
  }
  /// Reads saved history off the main thread and adds what `visits` lacks. A clear while it read
  /// makes it read again, so a cleared visit never comes back.
  private func readVisits(from day: String?) async {
    let library = library
    while true {
      let clears = historyClears
      let read = await Task.detached(priority: .userInitiated) { library.visits(from: day) }.value
      guard clears == historyClears else { continue }
      let have = Set(visits.map(\.id))
      let fresh = read.filter { !have.contains($0.id) }
      if !fresh.isEmpty { visits = (visits + fresh).sorted { $0.date > $1.date } }
      return
    }
  }
  /// Every saved day in `visits`, for what reads past the launch window: search, recall, an older
  /// day, clearing, imports and the search index. Reads once; later calls return at once.
  func loadAllVisits() async {
    await recentLoad?.value
    guard !allVisitsLoaded else { return }
    let load: Task<Void, Never> = fullLoad ?? Task { await self.readVisits(from: nil) }
    fullLoad = load
    await load.value
    allVisitsLoaded = true
  }
  /// Whether `day` is older than the launch copy of history holds.
  func beforeLaunchHistory(_ day: Date) -> Bool { !allVisitsLoaded && day < Library.launchHistoryStart() }
  /// A day's description (index/days), read off the main thread the first time the day shows.
  func loadTimeline(_ key: String) async {
    guard timelines[key] == nil else { return }
    let library = library, clears = historyClears
    let value = await Task.detached(priority: .userInitiated) { library.load(DayTimeline.self, from: "index/days/\(key).json") }.value
    if let value, timelines[key] == nil, clears == historyClears { timelines[key] = value }
  }
  /// Drops the search vectors of visits no longer saved. The ids come from the files, not
  /// `visits`: that holds only the launch window, and the older days' vectors must stay.
  func pruneSemanticIndex() {
    let library = library, root = library.root
    Task.detached(priority: .utility) {
      let ids = Set(library.visits().map(\.id))
      try? await SemanticSearchService.shared.prune(library: root, ids: ids)
    }
  }
  func addProject() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "Add project"
    if panel.runModal() == .OK, let url = panel.url,
      !projects.contains(where: { $0.path == url.path })
    {
      if insideBrokData(url.path) { return refuseBrokDataFolder() }
      projects.append(Project(name: url.lastPathComponent, path: url.path, source: .added))
      saveProjects()
      warnIfHoldsBrokData([url.path])
    }
  }
  /// A folder inside Brok's own data (the library, its Anywhere folder, its website data):
  /// never a project, as AgentModel.send refuses to work in one.
  func insideBrokData(_ path: String) -> Bool {
    AgentFileGuard.leadsInto(path, roots: AgentFileGuard.brokPrivateRoots(
      home: FileManager.default.homeDirectoryForCurrentUser, library: library.root))
  }
  func refuseBrokDataFolder() {
    ToastCenter.shared.show("This folder is inside Brok's own data, which assistants never work in. Choose another folder.")
  }
  /// A folder just added that is the home folder, ~/Library or holds Brok's library: it stays
  /// a project (people do work in their home folder), and a card says Brok's own files stay out
  /// of reach (AgentFileGuard.brokPrivateRoots, denied by every agent's file guard). It stays
  /// until the person closes it.
  func warnIfHoldsBrokData(_ paths: [String]) {
    let home = FileManager.default.homeDirectoryForCurrentUser
    guard paths.contains(where: { AgentFileGuard.holdsBrokData($0, home: home, library: library.root) }) else { return }
    ToastCenter.shared.show(
      "This folder contains Brok's own data. Brok will keep its own files out of reach of assistants working here.",
      id: "brok-data-project", duration: nil, opaque: true)
  }
  func saveProjects() {
    do {
      try library.save(projects, to: "projects/projects.json")
      try library.saveText(
        projects.map { "- \($0.name): \($0.path)" }.joined(separator: "\n"), to: "projects/INDEX.md"
      )
    } catch { notice = error.localizedDescription }
    refreshProjectKinds()
  }
  func shutdown() {
    if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
    inputMonitor = nil
    cancelBehaviorHistoryPreparation()
    lifecycle?.cancel()
    memoryPressure?.cancel()
    kindsTask?.cancel()
    timelineDebounce?.cancel()
    for job in intelligenceTasks.values { job.cancel() }
    for id in Array(tasks.keys) { endTask(id) }
    server?.stop()
    try? FileManager.default.removeItem(at: socketDirectory)
    persistNow()
  }
}
