import BrokCore
import Foundation

public struct ToolDispatchRequest: Sendable {
  public var callID: String
  public var toolName: String
  public var arguments: JSONValue
  public var turnID: String
  public var threadID: String
  public var sessionID: String
  public var agentID: String
  public var fenceToken: Int64
  public var autonomy: AutonomyMode
  public var hasTrustedOwnerIntent: Bool
  public var userTimeZone: TimeZone

  public init(
    callID: String,
    toolName: String,
    arguments: JSONValue,
    turnID: String,
    threadID: String,
    sessionID: String,
    agentID: String,
    fenceToken: Int64,
    autonomy: AutonomyMode,
    hasTrustedOwnerIntent: Bool,
    userTimeZone: TimeZone = .current
  ) {
    self.callID = callID
    self.toolName = toolName
    self.arguments = arguments
    self.turnID = turnID
    self.threadID = threadID
    self.sessionID = sessionID
    self.agentID = agentID
    self.fenceToken = fenceToken
    self.autonomy = autonomy
    self.hasTrustedOwnerIntent = hasTrustedOwnerIntent
    self.userTimeZone = userTimeZone
  }
}

public typealias ExternalToolHandler = @Sendable (ToolDefinition, JSONValue) async throws -> UntrustedToolOutput

/// Executes BrokCore in-process tools (`memory_read`, `memory_find`, `history_search`, `brok_find_tools`,
/// `brok_call_tool`, `swarm_post`), browser actions, and computer commands under `TurnFenceStore`,
/// `ApprovalGate`, `<untrusted_data>` wrapping, `LocalTimeAnnotator`, and `SecretRedactor`.
public actor BrokToolDispatcher {
  private let turnStore: TurnFenceStore
  private let memoryStore: MemoryStore?
  private let swarmBoard: SwarmBoard?
  private let toolCatalog: ToolCatalog
  private let approvalGate: ApprovalGate
  private let secretStore: any SecretStorePort
  private let browserProvider: (any BrowserProviderPort)?
  private let computerProvider: (any ComputerProviderPort)?
  private var externalHandlers: [String: ExternalToolHandler] = [:]

  public init(
    turnStore: TurnFenceStore,
    memoryStore: MemoryStore? = nil,
    swarmBoard: SwarmBoard? = nil,
    toolCatalog: ToolCatalog = ToolCatalog(),
    approvalGate: ApprovalGate = ApprovalGate(),
    secretStore: any SecretStorePort = InMemorySecretVault(),
    browserProvider: (any BrowserProviderPort)? = nil,
    computerProvider: (any ComputerProviderPort)? = nil
  ) {
    self.turnStore = turnStore
    self.memoryStore = memoryStore
    self.swarmBoard = swarmBoard
    self.toolCatalog = toolCatalog
    self.approvalGate = approvalGate
    self.secretStore = secretStore
    self.browserProvider = browserProvider
    self.computerProvider = computerProvider
  }

  public func registerExternalHandler(for toolName: String, handler: @escaping ExternalToolHandler) {
    externalHandlers[toolName] = handler
  }

  public func dispatch(
    _ request: ToolDispatchRequest,
    onApprovalPrompt: @escaping @Sendable (ApprovalRequest) async -> Void
  ) async -> String {
    let secrets = await secretStore.allSecretValues()
    do {
      let rawOutput = try await performDispatch(request, onApprovalPrompt: onApprovalPrompt)
      return SecretRedactor.redact(rawOutput, secrets: secrets)
    } catch {
      let redactedErr = SecretRedactor.redact(error.localizedDescription, secrets: secrets)
      return "Tool error (\(request.toolName)): \(redactedErr)"
    }
  }

  private func performDispatch(
    _ req: ToolDispatchRequest,
    onApprovalPrompt: @escaping @Sendable (ApprovalRequest) async -> Void
  ) async throws -> String {
    // 1. Built-in in-process BrokCore tools
    switch req.toolName {
    case "memory_read":
      guard let memoryStore else { return "Memory store is unavailable." }
      let id = req.arguments.objectValue?["id"]?.stringValue ?? ""
      guard let entry = try await memoryStore.read(id: id) else {
        return "Memory entry '\(id)' not found."
      }
      return "\(entry.area.rawValue)/\(entry.slug) [\(entry.status.rawValue)]: \(entry.body)"

    case "memory_find":
      guard let memoryStore else { return "Memory store is unavailable." }
      let query = req.arguments.objectValue?["query"]?.stringValue ?? ""
      let limit = Int(req.arguments.objectValue?["limit"]?.intValue ?? 10)
      let apps = await toolCatalog.connectedAppIDs()
      let entries = try await memoryStore.find(query: query, connectedApps: apps, limit: limit)
      if entries.isEmpty { return "No matching memory entries." }
      return entries.map { "[\($0.id)] \($0.area.rawValue)/\($0.slug): \($0.body)" }.joined(separator: "\n")

    case "history_search":
      let tool = HistorySearchTool(turnStore: turnStore)
      let obj = req.arguments.objectValue ?? [:]
      let searchReq = HistorySearchRequest(
        query: obj["query"]?.stringValue,
        threadID: obj["thread_id"]?.stringValue,
        fromMs: obj["from_ms"]?.intValue,
        toMs: obj["to_ms"]?.intValue,
        aroundMessageID: obj["around"]?.stringValue,
        limit: Int(obj["limit"]?.intValue ?? 15)
      )
      let response = try await tool.search(searchReq)
      if response.messages.isEmpty { return "No matching conversation messages." }
      return response.messages.map { "[\($0.id)] (\($0.role.rawValue)): \($0.content)" }.joined(separator: "\n")

    case "brok_find_tools":
      let query = req.arguments.objectValue?["query"]?.stringValue ?? ""
      let limit = Int(req.arguments.objectValue?["limit"]?.intValue ?? 20)
      let matches = await toolCatalog.findTools(query: query, limit: limit)
      if matches.isEmpty { return "No matching tools found." }
      return matches.map { "\($0.name) (server: \($0.serverID)): \($0.description)" }.joined(separator: "\n")

    case "swarm_post":
      guard let swarmBoard else { return "Swarm board is unavailable." }
      let obj = req.arguments.objectValue ?? [:]
      let teamID = obj["team_id"]?.stringValue ?? "default"
      let body = obj["body"]?.stringValue ?? ""
      let msg = try await turnStore.withTurnLock(turnID: req.turnID, fenceToken: req.fenceToken) {
        SwarmMessage(teamID: teamID, fromAgentID: req.agentID, body: body)
      }
      await swarmBoard.post(msg)
      return "Posted swarm update \(msg.id) to team \(teamID)."

    case "brok_call_tool":
      let targetName = req.arguments.objectValue?["name"]?.stringValue ?? ""
      let nestedArgs = req.arguments.objectValue?["arguments"] ?? .object([:])
      guard let resolution = await toolCatalog.resolveToolCall(name: targetName, sessionID: req.sessionID) else {
        return "Tool '\(targetName)' not found in catalog."
      }
      var resultText = try await executeCatalogTool(
        definition: resolution.tool,
        arguments: nestedArgs,
        request: req,
        onApprovalPrompt: onApprovalPrompt
      )
      if let guide = resolution.injectedServerGuide {
        resultText = "[Server Guide for \(resolution.tool.serverID)]\n\(guide)\n\n\(resultText)"
      }
      return resultText

    default:
      if let resolution = await toolCatalog.resolveToolCall(name: req.toolName, sessionID: req.sessionID) {
        var resultText = try await executeCatalogTool(
          definition: resolution.tool,
          arguments: req.arguments,
          request: req,
          onApprovalPrompt: onApprovalPrompt
        )
        if let guide = resolution.injectedServerGuide {
          resultText = "[Server Guide for \(resolution.tool.serverID)]\n\(guide)\n\n\(resultText)"
        }
        return resultText
      }
      return "Unknown tool '\(req.toolName)'."
    }
  }

  private func executeCatalogTool(
    definition: ToolDefinition,
    arguments: JSONValue,
    request: ToolDispatchRequest,
    onApprovalPrompt: @escaping @Sendable (ApprovalRequest) async -> Void
  ) async throws -> String {
    let evaluation = try await approvalGate.evaluate(
      turnID: request.turnID,
      agentID: request.agentID,
      toolName: definition.name,
      arguments: arguments,
      risk: definition.risk,
      autonomy: request.autonomy,
      hasTrustedOwnerIntent: request.hasTrustedOwnerIntent
    )

    switch evaluation {
    case .allow:
      break
    case .deny(let reason):
      return "Tool '\(definition.name)' denied: \(reason)"
    case .requireApproval(let approvalReq):
      let approved = try await approvalGate.requestAndWait(approvalReq, onPrompt: onApprovalPrompt)
      guard approved else {
        return "User declined approval for '\(definition.name)'."
      }
    }

    // Verify monotonic fence before running any side-effecting external tool
    if definition.risk == .externalCommit || definition.risk == .paymentOrDestructiveHost {
      try await turnStore.markOutsideActionStarted(turnID: request.turnID, fenceToken: request.fenceToken)
      await approvalGate.markUncertainSideEffect(callID: request.callID)
    } else {
      _ = try await turnStore.withTurnLock(turnID: request.turnID, fenceToken: request.fenceToken) { true }
    }

    let rawOutput: UntrustedToolOutput
    if let handler = externalHandlers[definition.name] {
      rawOutput = try await handler(definition, arguments)
    } else if definition.serverID == "browser", let browserProvider {
      let scope = BrowserSessionScope(sessionID: request.sessionID, agentID: request.agentID)
      let handle = try await browserProvider.openSession(scope: scope)
      let url = arguments.objectValue?["url"]?.stringValue ?? ""
      rawOutput = try await browserProvider.execute(action: .navigate(url: url), in: handle)
    } else if definition.serverID == "computer", let computerProvider {
      let handle = try await computerProvider.ensureStarted(for: request.agentID)
      let cmd = arguments.objectValue?["command"]?.stringValue ?? "echo ok"
      rawOutput = try await computerProvider.runCommand(
        SandboxedCommand(executable: "/bin/sh", arguments: ["-c", cmd]),
        on: handle
      )
    } else {
      return "No active handler registered for '\(definition.name)'."
    }

    let wrapped: String
    if rawOutput.isExternalUntrusted {
      wrapped = UntrustedDataFencing.wrap(source: rawOutput.source, content: rawOutput.content)
    } else {
      wrapped = rawOutput.content
    }

    if let timeNote = LocalTimeAnnotator.annotate(texts: [rawOutput.content], timeZone: request.userTimeZone) {
      return wrapped + "\n" + timeNote
    }
    return wrapped
  }
}
