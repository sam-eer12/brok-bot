import BrokCore
import Foundation

public struct EngineRouterConfig: Sendable {
  public var connections: [String: ProviderConnection]
  public var secretStore: any SecretStorePort
  public var openCodePath: String?
  public var antigravityPath: String?
  public var browserMCPPath: String?
  public var paths: BrokPaths

  public init(
    connections: [String: ProviderConnection] = [:],
    secretStore: any SecretStorePort = KeychainSecretVault(),
    openCodePath: String? = nil,
    antigravityPath: String? = nil,
    browserMCPPath: String? = nil,
    paths: BrokPaths = .defaultPaths
  ) {
    self.connections = connections
    self.secretStore = secretStore
    self.openCodePath = openCodePath
    self.antigravityPath = antigravityPath
    self.browserMCPPath = browserMCPPath
    self.paths = paths
  }
}

public enum EngineRouterError: Error, LocalizedError, Sendable {
  case missingProviderConnection
  case missingExecutable(String)

  public var errorDescription: String? {
    switch self {
    case .missingProviderConnection:
      return "No provider connection configured for this agent turn."
    case .missingExecutable(let name):
      return "Required CLI executable not found: \(name)"
    }
  }
}

/// Bridges `BrokCore.LocalSwiftRuntime` to `BrokDirectEngine`, `OpenCodeDriver`, and `AntigravityDriver`.
public actor EngineRouter {
  private let directEngine: BrokDirectEngine
  private let turnStore: TurnFenceStore
  private let approvalGate: ApprovalGate
  private let toolCatalog: ToolCatalog
  private var config: EngineRouterConfig

  public init(
    directEngine: BrokDirectEngine,
    turnStore: TurnFenceStore,
    approvalGate: ApprovalGate,
    toolCatalog: ToolCatalog,
    config: EngineRouterConfig
  ) {
    self.directEngine = directEngine
    self.turnStore = turnStore
    self.approvalGate = approvalGate
    self.toolCatalog = toolCatalog
    self.config = config
  }

  public func updateConfig(_ newConfig: EngineRouterConfig) {
    self.config = newConfig
  }

  public func makeExecutor() -> TurnExecutor {
    { [weak self] context in
      guard let self else {
        throw EngineRouterError.missingProviderConnection
      }
      return try await self.execute(context)
    }
  }

  private func execute(_ context: TurnExecutionContext) async throws -> TurnExecutionResult {
    switch context.agent.engine {
    case .brokNativeBYOK:
      let connectionID = context.submission.connectionID ?? context.agent.modelSelection?.connectionID
      guard let connectionID, let connection = config.connections[connectionID] else {
        throw EngineRouterError.missingProviderConnection
      }
      let modelID = context.submission.modelID ?? context.agent.modelSelection?.modelID ?? ""
      let effortStr = context.submission.effort ?? context.agent.modelSelection?.effort.rawValue
      let effort = effortStr.flatMap(ModelEffort.init(rawValue:)) ?? .medium
      let apiKey = try await config.secretStore.getSecret(forAccount: "provider:\(connection.id)")
      let tools = await toolCatalog.upfrontTools()

      let req = DirectEngineRequest(
        turnID: context.submission.turnID,
        threadID: context.submission.threadID,
        sessionID: context.submission.sessionID,
        agentID: context.agent.id,
        fenceToken: context.lease.fenceToken,
        connection: connection,
        modelID: modelID,
        effort: effort,
        apiKey: apiKey,
        systemPrompt: context.agent.systemInstructions,
        userPrompt: context.submission.prompt,
        tools: tools,
        autonomy: context.agent.autonomyMode,
        hasTrustedOwnerIntent: context.submission.hasTrustedOwnerIntent
      )
      return try await directEngine.runTurn(req, emit: context.emit, dequeueSteer: context.dequeueSteer)

    case .openCodeACP:
      guard let exe = config.openCodePath else {
        throw EngineRouterError.missingExecutable("opencode")
      }
      let spec = OpenCodeDriver.launchSpec(
        executablePath: exe,
        configFolder: config.paths.openCodeConfigDirectory,
        stablePrompt: context.agent.systemInstructions,
        browserMCPBinaryPath: config.browserMCPPath
      )
      let transport = try SubprocessACPTransport(
        executableURL: URL(fileURLWithPath: spec.executablePath),
        arguments: spec.arguments,
        environment: ProcessInfo.processInfo.environment.merging(spec.environment) { _, new in new },
        workingDirectory: context.submission.workspacePath.map { URL(fileURLWithPath: $0) }
      )
      let session = ACPSession(
        transport: transport,
        dialect: OpenCodeDriver.dialect,
        approvalGate: approvalGate,
        turnStore: turnStore
      )
      let result = try await session.runTurn(
        turnID: context.submission.turnID,
        threadID: context.submission.threadID,
        agentID: context.agent.id,
        fenceToken: context.lease.fenceToken,
        workspacePath: context.submission.workspacePath ?? FileManager.default.currentDirectoryPath,
        prompt: context.submission.prompt,
        modelID: context.submission.modelID ?? context.agent.modelSelection?.modelID,
        effort: context.agent.modelSelection?.effort,
        autonomy: context.agent.autonomyMode,
        hasTrustedOwnerIntent: context.submission.hasTrustedOwnerIntent,
        mcpServers: spec.mcpServers,
        emit: context.emit
      )
      await session.cancel()
      return TurnExecutionResult(finalText: result.text, stopReason: result.stopReason)

    case .antigravityACP:
      guard let exe = config.antigravityPath ?? AntigravityDriver.discoverExecutable() else {
        throw EngineRouterError.missingExecutable("agy")
      }
      let workspace = context.submission.workspacePath ?? FileManager.default.currentDirectoryPath
      let spec = AntigravityDriver.launchSpec(
        executablePath: exe,
        grantedWorkspaces: [workspace],
        browserMCPBinaryPath: config.browserMCPPath
      )
      let transport = try SubprocessACPTransport(
        executableURL: URL(fileURLWithPath: spec.executablePath),
        arguments: spec.arguments,
        environment: ProcessInfo.processInfo.environment.merging(spec.environment) { _, new in new },
        workingDirectory: URL(fileURLWithPath: workspace)
      )
      let session = ACPSession(
        transport: transport,
        dialect: AntigravityDriver.dialect,
        approvalGate: approvalGate,
        turnStore: turnStore
      )
      let result: ACPPromptResult
      do {
        result = try await session.runTurn(
          turnID: context.submission.turnID,
          threadID: context.submission.threadID,
          agentID: context.agent.id,
          fenceToken: context.lease.fenceToken,
          workspacePath: workspace,
          prompt: context.submission.prompt,
          modelID: context.submission.modelID ?? context.agent.modelSelection?.modelID,
          effort: context.agent.modelSelection?.effort,
          autonomy: context.agent.autonomyMode,
          hasTrustedOwnerIntent: context.submission.hasTrustedOwnerIntent,
          mcpServers: spec.mcpServers,
          emit: context.emit
        )
      } catch {
        await session.cancel()
        throw error
      }
      await session.cancel()
      return TurnExecutionResult(finalText: result.text, stopReason: result.stopReason)
    }
  }
}
