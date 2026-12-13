import Network
import os
import BrokKit
import BrokHarness
import SwiftUI
import WebKit

// An agent's browser task: its saved session record, the task's grants and state, and beginning
// and ending tasks.
struct SessionRecord: Codable {
  var urls: [String]
  var active: Int
  /// One per address; optional so older session files restore with every tab unpinned.
  var pinned: [Bool]?
  /// One per address, so a tab that has not loaded yet still shows its name.
  var titles: [String]?
  /// What the main view showed (`ShellSection`), so a launch comes back to it. Optional, so an
  /// older session file restores the selected tab as before.
  var section: String?
}
struct BrowserTask {
  /// Sites where this task's routine steps go ahead without a card (RoutineGrants), from its
  /// Allow for this task.
  var routineSites: Set<String> = []
  var capability: Capability
  var file: URL
  var isolated: Bool
  var allowActions: Bool
  var tabs: [BrowserTab]
  var store: WKWebsiteDataStore
  var allowMac = false
  /// Relay's own run: its orchestration tools (RelayTools) answer only for this task.
  var allowRelay = false
  /// The task of the agent that called this one (AppPeerHost): its standing and level are this task's.
  var caller: String?
  var finished = false
  /// An outside agent's sites (OutsideAgents): open and go refuse other addresses, and its tabs
  /// do not follow a redirect or link out of them.
  var allows: (@Sendable (URL) -> Bool)?
  /// Clicks, types and selects in a row since the last do, for the fast-steps hint.
  var simpleActions = 0
  /// The one sign-in or pay press each tab's last secure card submit covers, keyed by tab id, so
  /// an action on another tab leaves it. Tab ids are never reused: a closed tab's pass covers nothing.
  var securePasses: [String: SecureCard.Pass] = [:]
  /// The repl tool's JavaScript context, kept for the task so values persist between calls.
  var repl: Repl?
  /// The tab of the latest call, where a repl program's `page` starts, and the last page each tab
  /// returned, so a program resolves refs the model saw outside it.
  var lastTab: String?
  var pages: [String: [String: Any]] = [:]
  /// Asks already shown for this task. A repeat for the same element and effect is one ask.
  var pendingApprovals: [ApprovalGate.ActionIntent] = []
  /// Sites whose consent overlay Brok already answered (or tried to) for this task: once each.
  var consentHosts: Set<String> = []
  /// Each tab's latest screenshot for click_point (PointClickBridge), in memory; one click each.
  var shots: [String: PointClick.Shot] = [:]
  /// Set for a paired outside app. One task, the sites it started on, gone when the task ends.
  var pass: TaskPass?
  /// Sites whose kept sign-in this task already used or was refused (useKeptSignIn): once each.
  var keptAsked: Set<String> = []
  /// The Mac script shown for approval. `MacScriptRun` hashes the source before the ask and
  /// hashes this slot again before the run. A difference refuses the run.
  var scriptToRun: String?
  /// Writes through connected apps since the person last allowed more (ConnectedApps.writeLimit).
  var appWrites = 0
  /// The connected apps the run `appRun` already called, for the outside-content rule
  /// (OutsideContent.swift); a new run on the task starts with none.
  var appRun = ""
  var appsUsed: Set<String> = []
  var gmailReads: [String: ConnectedApps.GmailReadScope] = [:]
  /// Emails and messages sent in this task (Connections); at the limit the person is asked
  /// before more may be sent.
  var sends = 0
  /// The threads an unattended run saved a draft in, by its run's id: one draft per thread per run.
  var unattendedDrafts: (run: String, threads: Set<String>) = ("", [])
}

extension BrowserModel {
  /// `current` is the tab a page task works in (the active tab unless Brok's host binding
  /// pinned the one the user's message carried).
  func beginTask(isolated: Bool, allowActions: Bool, includeCurrent: Bool, current: BrowserTab? = nil, allowMac: Bool = false, allowRelay: Bool = false)
    throws -> BrowserTask
  {
    let id = UUID().uuidString
    let cap = Capability(socket: socketPath, task: id)
    let file = socketDirectory.appendingPathComponent(id + ".json")
    try cap.write(to: file)
    // Agent pages never use the user's default store, so a proxy on that store cannot leak.
    // A task that may use sign-ins gets a new persistent store of its own (TaskStores).
    // not run on a real Mac
    let store = isolated ? WKWebsiteDataStore.nonPersistent() : taskStores.make()
    if store === WKWebsiteDataStore.default() {
      throw BrokError.invalid("An agent task cannot use the default data store.")
    }
    var task = BrowserTask(
      capability: cap, file: file, isolated: isolated, allowActions: allowActions, tabs: [],
      store: store)
    if includeCurrent && !isolated {
      // The user's tab is not this task's. The page moves into a tab the task owns. A failed move
      // refuses the task. The page can be asleep when the task starts from a thread or from Start.
      guard AgentTabGate.maySetProxy(
        owner: id,
        openedWith: false,
        defaultStore: store === WKWebsiteDataStore.default()
      ) else {
        throw BrokError.invalid("An agent tab cannot use the default data store.")
      }
      guard let active = current ?? active, !active.privateMode, !active.hiddenFromAgents, !active.address.isEmpty else {
        throw BrokError.invalid("The current page cannot move into an agent tab.")
      }
      active.wake()
      let moved = BrowserTab(privateMode: false, owner: id, store: store)
      moved.assistantBlocks = { [weak self] u in self?.assistantScope(forTask: id)?.scope.blocks(u.absoluteString) == true }
      guard AgentTabGate.mayDrive(
        owner: moved.owner,
        task: id,
        defaultStore: moved.web.configuration.websiteDataStore === WKWebsiteDataStore.default()
      ) else {
        throw BrokError.invalid("The current page cannot move into an agent tab.")
      }
      do { try moved.navigate(active.address) } catch {
        throw BrokError.invalid("The current page could not move into an agent tab.")
      }
      task.tabs.append(moved)
    }
    task.allowMac = allowMac
    task.allowRelay = allowRelay
    // Every task, paired or not, has a site list. The first site asks before it is recorded.
    task.pass = TaskPass.begin(taskID: id)
    tasks[id] = task
    return task
  }
  func endTask(_ id: String) {
    guard let task = tasks.removeValue(forKey: id) else { return }
    personalTasks.remove(id)
    keptUsed[id] = nil
    consecutiveToolFailures[id] = nil
    // Revocation always happens, even if recording has failed.
    let context = behaviorContexts.removeValue(forKey: id)
    MacControl.shared.forget(id)
    MacBackground.shared.end(id)
    TaskShelf.shared.taskEnded(id)
    secureCards.taskEnded(id)
    Task { await Engines.shared.close(Engines.taskThread(id)) }
    try? FileManager.default.removeItem(at: task.file)
    try? FileManager.default.removeItem(at: PluginHost.toolListFile(for: task))
    // A run that ends before its agent starts leaves no handed-back tab for a much later run; the
    // tab's mark still names the check, so Hand back is offered again.
    if let thread = agentTabs.runs[id]?.threadID { handBacks[thread] = nil }
    let kept = agentTabs.taskEnded(id, tabs: task.tabs)
    for tab in task.tabs where tab.owner == id && !kept.contains(tab.id) && !takeoverCards.open.contains(where: { $0.tab === tab }) {
      tab.discardPage()
    }
    taskStores.release()
    // An integrity scan can hold the ledger lock. Revoke authority and release pages
    // before that wait; keep the synchronized revocation event afterward.
    if let context { recordBehavior(context, .capabilityRevoked) }
  }
  /// The task stores a page can still use: each running task's, and that of every tab wherever it
  /// is held (a handed-over page, a task, the agent board, a hand-back).
  func taskStoresInUse() -> Set<UUID> {
    var stores = tasks.values.map(\.store)
    let held = tabs + tasks.values.flatMap(\.tabs) + agentTabs.entries.map(\.tab) + Array(handBacks.values)
      + takeoverCards.open.map(\.tab)
    stores += held.map { $0.web.configuration.websiteDataStore }
    return Set(stores.compactMap(\.identifier))
  }

  /// The CLI behind task `id` runs on the engines and waits on one tool call at least a secure
  /// card's life, so a card in its call may live that long. Cursor and Gemini stop a call at
  /// 118 s, and their cards keep the 110 s window.
  func longCards(task id: String) async -> Bool {
    guard let hub = agentTabs.hub, let cli = hub.runs.last(where: { $0.taskID == id })?.engineRequest?.cli,
      let wait = await hub.engines.cardWait(for: cli) else { return false }
    return wait >= .seconds(SecureCard.life)
  }
}
