import BrokCore
import BrokEngines
import Foundation
import Observation

public enum SidebarSection: String, CaseIterable, Identifiable, Sendable {
  case today
  case chat
  case agents
  case swarm
  case automations
  case apps
  case memory
  case usage
  case settings

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .today: return "Today"
    case .chat: return "Brok Chat"
    case .agents: return "Agents & Teams"
    case .swarm: return "Swarm Board"
    case .automations: return "Automations"
    case .apps: return "Apps & Vault"
    case .memory: return "Memory & Skills"
    case .usage: return "Usage"
    case .settings: return "Settings"
    }
  }

  public var systemImage: String {
    switch self {
    case .today: return "sun.max"
    case .chat: return "bubble.left.and.bubble.right"
    case .agents: return "person.3"
    case .swarm: return "square.grid.3x3"
    case .automations: return "clock.arrow.2.circlepath"
    case .apps: return "key.horizontal"
    case .memory: return "brain"
    case .usage: return "chart.bar"
    case .settings: return "gearshape"
    }
  }
}

public struct ChatMessageItem: Identifiable, Equatable, Sendable {
  public var id: String
  public var role: MessageRole
  public var agentID: String
  public var content: String
  public var thinking: String
  public var toolEvents: [String]
  public var createdAt: Date

  public init(
    id: String = UUID().uuidString,
    role: MessageRole,
    agentID: String = AgentProfile.brokMain.id,
    content: String,
    thinking: String = "",
    toolEvents: [String] = [],
    createdAt: Date = Date()
  ) {
    self.id = id
    self.role = role
    self.agentID = agentID
    self.content = content
    self.thinking = thinking
    self.toolEvents = toolEvents
    self.createdAt = createdAt
  }
}

public struct LocalModelServerStatus: Equatable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var baseURL: String
  public var reachable: Bool
  public var models: [String]

  public init(id: String, name: String, baseURL: String, reachable: Bool, models: [String] = []) {
    self.id = id
    self.name = name
    self.baseURL = baseURL
    self.reachable = reachable
    self.models = models
  }
}

public enum SettingsCategory: String, CaseIterable, Identifiable, Sendable {
  case general
  case providers
  case connectors
  case computer
  case voice
  case updates

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .general: return "General"
    case .providers: return "Providers & Models"
    case .connectors: return "Connectors & MCP"
    case .computer: return "Computer & VMs"
    case .voice: return "Voice & Shortcuts"
    case .updates: return "Updates"
    }
  }

  public var systemImage: String {
    switch self {
    case .general: return "slider.horizontal.3"
    case .providers: return "cpu"
    case .connectors: return "cable.connector"
    case .computer: return "desktopcomputer"
    case .voice: return "waveform"
    case .updates: return "arrow.down.circle"
    }
  }
}

/// Primary `@Observable` presentation model for Brok Bot.
/// Communicates with the agent orchestrator **exclusively through `any RuntimeBackendPort`** (Seam 1),
/// allowing identical UI behavior over `LocalSwiftRuntime` or any v2 `RemoteCloudRuntime`.
@MainActor
@Observable
public final class BrokAppState {
  public let runtime: any RuntimeBackendPort
  public let voiceController: LocalVoiceController
  public let updateManager: BrokUpdateManager

  // Optional local-only stores for Memory/Usage/Connectors inspection & BYOK config
  public let memoryStore: MemoryStore?
  public let usageLedger: UsageLedgerStore?
  public let secretStore: (any SecretStorePort)?
  public let toolCatalog: ToolCatalog?
  public let localRuntime: LocalSwiftRuntime?
  public let engineRouter: EngineRouter?
  public let toolDispatcher: BrokToolDispatcher?
  public let browserProvider: LocalWebKitBrowserProvider?

  // Navigation & Appearance
  public var selectedSection: SidebarSection = .chat
  public var selectedSettingsCategory: SettingsCategory = .general
  public var sidebarCollapsed: Bool = false
  public var sidebarRail: Bool = false
  public var appearancePreference: AppearancePreference = .system
  public var showOnboarding: Bool = false
  public var showQuickBar: Bool = false
  public var keepAwakeWhileWorking: Bool = false {
    didSet {
      if keepAwakeWhileWorking && activeTurnID != nil {
        _ = powerAssertion.acquire()
      } else {
        powerAssertion.release()
      }
    }
  }

  // Active Chat & Streaming Turn
  public var currentThreadID: String = "thread-brok-main"
  public var selectedAgentID: String = AgentProfile.brokMain.id
  public var selectedEngine: AgentEngineKind = .brokNativeBYOK
  public var selectedConnectionID: String? = nil
  public var selectedModelID: String = ""
  public var selectedEffort: ModelEffort = .medium
  public var selectedArtifactHTML: String? = nil

  public var messages: [ChatMessageItem] = []
  public var activeTurnID: String? = nil
  public var streamingAssistantText: String = ""
  public var streamingThinkingText: String = ""
  public var streamingToolEvents: [String] = []
  public var lastError: String? = nil

  // Approvals, Swarm, Workspace & Schedules
  public var pendingApprovals: [ApprovalPromptPayload] = []
  public var workspace: AgentWorkspaceSnapshot = AgentWorkspaceSnapshot(
    agents: [.brokMain],
    teams: [],
    schedules: [],
    activeTurnIDs: []
  )
  public var swarmMessages: [SwarmMessage] = []
  public var missedSchedules: [MissedScheduleNotice] = []
  public var memoryEntries: [MemoryEntry] = []
  public var learnedSkills: [LearnedSkillRecord] = []
  public var bundledSkills: [TrustedSkill] = BrokBundledResources.loadBundledSkills()
  public var usageTotals: UsageTotals = UsageTotals()
  public var configuredConnections: [ProviderConnection] = []
  public var localServers: [LocalModelServerStatus] = []
  public var antigravityBinaryPath: String? = AntigravityDriver.discoverExecutable()
  public var openCodeBinaryPath: String? = nil
  public var composioConnected: Bool = false
  public var connectedMCPServers: [String] = []

  private var eventStreamTask: Task<Void, Never>?
  private var paths: BrokPaths
  private let powerAssertion = PowerAssertionGuard()

  public init(
    runtime: any RuntimeBackendPort,
    memoryStore: MemoryStore? = nil,
    usageLedger: UsageLedgerStore? = nil,
    secretStore: (any SecretStorePort)? = nil,
    toolCatalog: ToolCatalog? = nil,
    localRuntime: LocalSwiftRuntime? = nil,
    engineRouter: EngineRouter? = nil,
    toolDispatcher: BrokToolDispatcher? = nil,
    browserProvider: LocalWebKitBrowserProvider? = nil,
    voiceController: LocalVoiceController = LocalVoiceController(),
    updateManager: BrokUpdateManager = BrokUpdateManager(),
    paths: BrokPaths = .defaultPaths,
    showOnboarding: Bool = false
  ) {
    self.runtime = runtime
    self.memoryStore = memoryStore
    self.usageLedger = usageLedger
    self.secretStore = secretStore
    self.toolCatalog = toolCatalog
    self.localRuntime = localRuntime
    self.engineRouter = engineRouter
    self.toolDispatcher = toolDispatcher
    self.browserProvider = browserProvider
    self.voiceController = voiceController
    self.updateManager = updateManager
    self.paths = paths
    self.showOnboarding = showOnboarding
    self.openCodeBinaryPath = Self.discoverOpenCode()
  }

  public func openUpdateSettings() {
    selectedSection = .settings
    selectedSettingsCategory = .updates
  }

  public func startHostServices() async {
    startListening()
    if let toolCatalog, let toolDispatcher {
      await NativeMacConnectorSuite.register(into: toolCatalog, dispatcher: toolDispatcher)
    }
    if let browserProvider {
      try? await browserProvider.startIPCServer(socketURL: paths.browserIPCSocketURL)
    }
    await updateManager.performLaunchCheckIfNeeded()
  }

  public func saveComposioAPIKey(_ key: String, toolkits: [String] = []) async throws {
    guard let secretStore else { return }
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    try await secretStore.setSecret(trimmed, forAccount: ComposioClient.secretAccountKey)
    composioConnected = true
    if let toolCatalog {
      let client = ComposioClient(secretStore: secretStore)
      _ = try? await client.syncIntoCatalog(toolCatalog, toolkits: toolkits)
    }
  }

  public func connectHTTPMCP(serverID: String, name: String, endpointURL: URL, bearerToken: String? = nil) async throws {
    let transport = HTTPMCPTransport(endpoint: endpointURL, bearerToken: bearerToken)
    let client = MCPClient(serverID: serverID, transport: transport)
    if let toolCatalog {
      _ = try await client.syncIntoCatalog(toolCatalog, connectorName: name)
    }
    if !connectedMCPServers.contains(name) {
      connectedMCPServers.append(name)
    }
  }

  public var visualState: BrokVisualState {
    if lastError != nil { return .error }
    if !pendingApprovals.isEmpty { return .needsYou }
    if voiceController.isListening { return .listening(level: voiceController.inputLevel) }
    if voiceController.isSpeaking { return .speaking(level: voiceController.speakingLevel) }
    if activeTurnID != nil {
      if !streamingThinkingText.isEmpty && streamingAssistantText.isEmpty && streamingToolEvents.isEmpty {
        return .thinking
      }
      return .working(activeJobs: max(1, workspace.activeTurnIDs.count))
    }
    return .idle
  }

  public func startListening() {
    guard eventStreamTask == nil else { return }
    let stream = runtime.events(for: EventSubscription(includeSwarmEvents: true))
    eventStreamTask = Task { [weak self] in
      do {
        for try await event in stream {
          guard let self, !Task.isCancelled else { break }
          self.handleWireEvent(event)
        }
      } catch {
        self?.lastError = error.localizedDescription
      }
    }
  }

  public func stopListening() {
    eventStreamTask?.cancel()
    eventStreamTask = nil
  }

  public func refreshWorkspace() async {
    do {
      workspace = try await runtime.listAgentsAndTeams()
    } catch {
      lastError = error.localizedDescription
    }
  }

  public func sendMessage(_ promptText: String, hasTrustedOwnerIntent: Bool = true) async {
    let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    lastError = nil

    // If a turn is already active, treat input as mid-turn steering
    if let turnID = activeTurnID {
      _ = try? await runtime.steerTurn(turnID: turnID, text: trimmed)
      messages.append(ChatMessageItem(role: .user, agentID: selectedAgentID, content: "[Steer] \(trimmed)"))
      return
    }

    messages.append(ChatMessageItem(role: .user, agentID: selectedAgentID, content: trimmed))
    streamingAssistantText = ""
    streamingThinkingText = ""
    streamingToolEvents = []

    let turnID = UUID().uuidString
    activeTurnID = turnID

    let submission = TurnSubmission(
      turnID: turnID,
      threadID: currentThreadID,
      agentID: selectedAgentID,
      prompt: trimmed,
      connectionID: selectedConnectionID,
      modelID: selectedModelID.isEmpty ? nil : selectedModelID,
      effort: selectedEffort.rawValue,
      hasTrustedOwnerIntent: hasTrustedOwnerIntent
    )

    do {
      _ = try await runtime.submitTurn(submission)
    } catch {
      activeTurnID = nil
      lastError = error.localizedDescription
    }
  }

  public func stopActiveTurn() async {
    guard let turnID = activeTurnID else { return }
    try? await runtime.stopTurn(turnID: turnID)
    finalizeStreamingDraftIfNeeded(fallbackNote: "Stopped.")
    activeTurnID = nil
  }

  public func resolveApproval(id: String, decision: ApprovalDecision) async {
    pendingApprovals.removeAll { $0.approvalID == id }
    try? await runtime.resolveApproval(approvalID: id, decision: decision)
  }

  public func addBYOKConnection(
    entry: ProviderEntry,
    apiKey: String,
    modelID: String,
    fieldValues: [ProviderField: String] = [:]
  ) async throws {
    let address = entry.address(fieldValues) ?? entry.baseURL
    let connID = "conn-\(entry.id)"
    let connection = ProviderConnection(
      id: connID,
      providerID: entry.id,
      displayName: entry.name,
      wire: entry.wire,
      baseURL: address,
      fieldValues: fieldValues,
      toolsEnabled: true
    )

    if !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let secretStore {
      try await secretStore.setSecret(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forAccount: "provider:\(connID)")
    }

    configuredConnections.removeAll { $0.id == connID }
    configuredConnections.append(connection)
    selectedConnectionID = connID
    if !modelID.isEmpty {
      selectedModelID = modelID
    }
    await syncEngineRouterConfig()
  }

  public func createAgent(_ profile: AgentProfile) async {
    guard let localRuntime else { return }
    await localRuntime.agentRegistry.upsertAgent(profile)
    await refreshWorkspace()
  }

  public func createTeam(_ team: AgentTeam) async {
    guard let localRuntime else { return }
    await localRuntime.agentRegistry.upsertTeam(team)
    await refreshWorkspace()
  }

  public func postSwarmMessage(teamID: String, body: String) async {
    let msg = SwarmMessage(teamID: teamID, fromAgentID: selectedAgentID, body: body)
    swarmMessages.append(msg)
    if let localRuntime {
      await localRuntime.swarmBoard.post(msg)
    }
  }

  public func upsertSchedule(_ schedule: ScheduleDefinition) async {
    do {
      try await runtime.mutateSchedule(.upsert(schedule))
      await refreshWorkspace()
    } catch {
      lastError = error.localizedDescription
    }
  }

  public func toggleSchedule(id: String, enabled: Bool) async {
    try? await runtime.mutateSchedule(.setEnabled(id: id, enabled: enabled))
    await refreshWorkspace()
  }

  public func deleteSchedule(id: String) async {
    try? await runtime.mutateSchedule(.delete(id: id))
    await refreshWorkspace()
  }

  public func refreshMemory(query: String = "") async {
    guard let memoryStore else { return }
    let apps = await toolCatalog?.connectedAppIDs() ?? []
    do {
      if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        memoryEntries = try await memoryStore.allEntries(includeArchived: false)
      } else {
        memoryEntries = try await memoryStore.find(query: query, connectedApps: apps, limit: 50)
      }
      learnedSkills = try await memoryStore.learnedSkills()
    } catch {
      lastError = error.localizedDescription
    }
  }

  public func archiveMemory(id: String) async {
    guard let memoryStore else { return }
    _ = try? await memoryStore.archive(id: id)
    await refreshMemory()
  }

  public func refreshUsage() async {
    guard let usageLedger else { return }
    do {
      usageTotals = try await usageLedger.totals()
    } catch {
      lastError = error.localizedDescription
    }
  }

  /// Probes local OpenAI-compatible servers (Ollama `11434`, LM Studio `1234`, llama.cpp `8080`).
  public func detectLocalModelServers() async {
    let targets: [(id: String, name: String, url: String)] = [
      ("ollama", "Ollama", "http://127.0.0.1:11434/v1"),
      ("lmstudio", "LM Studio", "http://127.0.0.1:1234/v1"),
      ("llamacpp", "llama.cpp", "http://127.0.0.1:8080/v1"),
    ]
    var results: [LocalModelServerStatus] = []
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 0.8
    let session = URLSession(configuration: config)

    for target in targets {
      guard let modelsURL = URL(string: target.url + "/models") else { continue }
      do {
        let (data, resp) = try await session.data(from: modelsURL)
        let ok = (resp as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
        var models: [String] = []
        if ok,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let list = obj["data"] as? [[String: Any]]
        {
          models = list.compactMap { $0["id"] as? String }
        }
        results.append(LocalModelServerStatus(
          id: target.id,
          name: target.name,
          baseURL: target.url,
          reachable: ok,
          models: models
        ))
      } catch {
        results.append(LocalModelServerStatus(
          id: target.id,
          name: target.name,
          baseURL: target.url,
          reachable: false
        ))
      }
    }
    localServers = results
  }

  private func syncEngineRouterConfig() async {
    guard let engineRouter, let secretStore else { return }
    let map = Dictionary(uniqueKeysWithValues: configuredConnections.map { ($0.id, $0) })
    await engineRouter.updateConfig(EngineRouterConfig(
      connections: map,
      secretStore: secretStore,
      openCodePath: openCodeBinaryPath,
      antigravityPath: antigravityBinaryPath,
      paths: paths
    ))
  }

  private func handleWireEvent(_ event: RuntimeWireEvent) {
    switch event {
    case .turnStarted(let turnID, let threadID, _, _):
      if threadID == currentThreadID {
        activeTurnID = turnID
      }
    case .textDelta(let turnID, _, let delta):
      guard turnID == activeTurnID else { return }
      streamingAssistantText += delta
    case .thinkingDelta(let turnID, _, let delta):
      guard turnID == activeTurnID else { return }
      streamingThinkingText += delta
    case .toolStarted(let turnID, _, _, let toolName):
      guard turnID == activeTurnID else { return }
      streamingToolEvents.append("Running \(toolName)…")
    case .toolFinished(let turnID, _, _, let toolName, let succeeded):
      guard turnID == activeTurnID else { return }
      streamingToolEvents.append("\(toolName): \(succeeded ? "done" : "failed")")
    case .approvalRequired(let payload):
      if !pendingApprovals.contains(where: { $0.approvalID == payload.approvalID }) {
        pendingApprovals.append(payload)
      }
    case .approvalResolved(let approvalID, _):
      pendingApprovals.removeAll { $0.approvalID == approvalID }
    case .swarmPosted(let msg):
      if !swarmMessages.contains(where: { $0.id == msg.id }) {
        swarmMessages.append(msg)
      }
    case .turnCompleted(let turnID, _, _):
      guard turnID == activeTurnID else { return }
      finalizeStreamingDraftIfNeeded()
      activeTurnID = nil
      Task { await refreshUsage() }
    case .turnStopped(let turnID, _, let reason):
      guard turnID == activeTurnID else { return }
      finalizeStreamingDraftIfNeeded(fallbackNote: reason ?? "Stopped")
      activeTurnID = nil
    case .turnFailed(let turnID, _, let error):
      guard turnID == activeTurnID else { return }
      finalizeStreamingDraftIfNeeded(fallbackNote: "Failed: \(error)")
      lastError = error
      activeTurnID = nil
    }
  }

  private func finalizeStreamingDraftIfNeeded(fallbackNote: String? = nil) {
    let text = streamingAssistantText.isEmpty ? (fallbackNote ?? "") : streamingAssistantText
    if !text.isEmpty || !streamingThinkingText.isEmpty || !streamingToolEvents.isEmpty {
      messages.append(ChatMessageItem(
        role: .assistant,
        agentID: selectedAgentID,
        content: text,
        thinking: streamingThinkingText,
        toolEvents: streamingToolEvents
      ))
    }
    streamingAssistantText = ""
    streamingThinkingText = ""
    streamingToolEvents = []
  }

  private static func discoverOpenCode() -> String? {
    let candidates = [
      "\(NSHomeDirectory())/.local/bin/opencode",
      "/opt/homebrew/bin/opencode",
      "/usr/local/bin/opencode",
    ]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  /// Creates a local in-process macOS `BrokAppState` wired to `LocalSwiftRuntime`,
  /// `BrokDirectEngine`, `OpenCodeDriver`, `AntigravityDriver`, and SQLite stores.
  public static func makeLocalDefault(
    paths: BrokPaths = .defaultPaths,
    inMemoryForTesting: Bool = false,
    httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
    secretStore: any SecretStorePort = KeychainSecretVault(),
    showOnboarding: Bool = false
  ) throws -> BrokAppState {
    let turnStore = inMemoryForTesting
      ? try TurnFenceStore(inMemory: true)
      : try TurnFenceStore(databaseURL: paths.workDatabaseURL)
    let memoryStore = inMemoryForTesting
      ? try MemoryStore(inMemory: true)
      : try MemoryStore(databaseURL: paths.memoryDatabaseURL)
    let usageLedger = inMemoryForTesting
      ? try UsageLedgerStore(inMemory: true)
      : try UsageLedgerStore(databaseURL: paths.usageDatabaseURL)

    let agentRegistry = AgentRegistry(seedPrimaryBrok: true)
    let swarmBoard = SwarmBoard(maxConcurrency: 3)
    let approvalGate = ApprovalGate()
    let toolCatalog = ToolCatalog()
    let scheduler = BrokScheduler()

    let browserProvider = LocalWebKitBrowserProvider()
    let computerProvider = HostMacComputerProvider()

    let dispatcher = BrokToolDispatcher(
      turnStore: turnStore,
      memoryStore: memoryStore,
      swarmBoard: swarmBoard,
      toolCatalog: toolCatalog,
      approvalGate: approvalGate,
      secretStore: secretStore,
      browserProvider: browserProvider,
      computerProvider: computerProvider
    )

    let directEngine = BrokDirectEngine(
      transport: httpTransport,
      turnStore: turnStore,
      usageLedger: usageLedger,
      toolDispatcher: dispatcher
    )

    let router = EngineRouter(
      directEngine: directEngine,
      turnStore: turnStore,
      approvalGate: approvalGate,
      toolCatalog: toolCatalog,
      config: EngineRouterConfig(secretStore: secretStore, paths: paths)
    )

    let runtime = LocalSwiftRuntime(
      turnStore: turnStore,
      agentRegistry: agentRegistry,
      swarmBoard: swarmBoard,
      approvalGate: approvalGate,
      scheduler: scheduler,
      executor: { context in
        let exec = await router.makeExecutor()
        return try await exec(context)
      }
    )

    return BrokAppState(
      runtime: runtime,
      memoryStore: memoryStore,
      usageLedger: usageLedger,
      secretStore: secretStore,
      toolCatalog: toolCatalog,
      localRuntime: runtime,
      engineRouter: router,
      toolDispatcher: dispatcher,
      browserProvider: browserProvider,
      paths: paths,
      showOnboarding: showOnboarding
    )
  }
}
