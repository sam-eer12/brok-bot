import BrokCore
import Foundation

public struct ACPDialect: Sendable, Equatable {
  public enum ModelSetting: Sendable, Equatable {
    case setModel
    case configOption(String)
    case onArgv
  }

  public var driverID: String
  public var model: ModelSetting
  public var effortOption: String?

  public init(driverID: String, model: ModelSetting = .setModel, effortOption: String? = "effort") {
    self.driverID = driverID
    self.model = model
    self.effortOption = effortOption
  }
}

public struct ACPPromptResult: Equatable, Sendable {
  public var sessionID: String
  public var text: String
  public var stopReason: String
}

/// Shared ACP stdio JSON-RPC session for `OpenCodeDriver` (`opencode acp`)
/// and `AntigravityDriver` (`agy acp --stdio --sandbox`).
public actor ACPSession {
  private let rpc: JSONRPCClient
  private let dialect: ACPDialect
  private let approvalGate: ApprovalGate
  private let turnStore: TurnFenceStore
  private var sessionID: String?

  public init(
    transport: any ACPByteTransport,
    dialect: ACPDialect,
    approvalGate: ApprovalGate,
    turnStore: TurnFenceStore
  ) {
    self.rpc = JSONRPCClient(transport: transport)
    self.dialect = dialect
    self.approvalGate = approvalGate
    self.turnStore = turnStore
  }

  public func runTurn(
    turnID: String,
    threadID: String,
    agentID: String,
    fenceToken: Int64,
    workspacePath: String,
    prompt: String,
    modelID: String?,
    effort: ModelEffort?,
    autonomy: AutonomyMode,
    hasTrustedOwnerIntent: Bool,
    mcpServers: [[String: JSONValue]] = [],
    emit: @escaping @Sendable (RuntimeWireEvent) async -> Void
  ) async throws -> ACPPromptResult {
    let collected = TextAccumulator()

    await rpc.start(
      onNotification: { notification in
        guard notification.method == "session/update" else { return }
        let update = notification.params["update"]?.objectValue ?? notification.params
        let kind = update["sessionUpdate"]?.stringValue ?? update["type"]?.stringValue ?? ""
        switch kind {
        case "agent_message_chunk", "message_chunk":
          let text = Self.extractText(from: update)
          if !text.isEmpty {
            await collected.append(text)
            await emit(.textDelta(turnID: turnID, threadID: threadID, delta: text))
          }
        case "agent_thought_chunk", "thought_chunk":
          let text = Self.extractText(from: update)
          if !text.isEmpty {
            await emit(.thinkingDelta(turnID: turnID, threadID: threadID, delta: text))
          }
        case "tool_call":
          let callID = update["toolCallId"]?.stringValue ?? UUID().uuidString
          let title = update["title"]?.stringValue ?? update["name"]?.stringValue ?? "tool"
          await emit(.toolStarted(turnID: turnID, threadID: threadID, callID: callID, toolName: title))
        case "tool_call_update":
          let status = update["status"]?.stringValue ?? ""
          if status == "completed" || status == "failed" {
            let callID = update["toolCallId"]?.stringValue ?? ""
            let title = update["title"]?.stringValue ?? "tool"
            await emit(.toolFinished(
              turnID: turnID,
              threadID: threadID,
              callID: callID,
              toolName: title,
              succeeded: status == "completed"
            ))
          }
        default:
          break
        }
      },
      onRequest: { [approvalGate, turnStore] request in
        guard request.method == "session/request_permission" else {
          return .object([:])
        }
        return await Self.handlePermissionRequest(
          params: request.params,
          turnID: turnID,
          agentID: agentID,
          fenceToken: fenceToken,
          autonomy: autonomy,
          hasTrustedOwnerIntent: hasTrustedOwnerIntent,
          approvalGate: approvalGate,
          turnStore: turnStore,
          emit: emit
        )
      }
    )

    // 1. Handshake
    _ = try await rpc.call(method: "initialize", params: [
      "protocolVersion": .int(1),
      "clientInfo": .object([
        "name": .string("BrokBot"),
        "version": .string("0.1.0"),
      ]),
      "clientCapabilities": .object([
        "fs": .object(["readTextFile": .bool(true), "writeTextFile": .bool(true)]),
      ]),
    ])

    // 2. Create session
    let newResult = try await rpc.call(method: "session/new", params: [
      "cwd": .string(workspacePath),
      "mcpServers": .array(mcpServers.map { .object($0) }),
    ])
    guard let activeSessionID = newResult.objectValue?["sessionId"]?.stringValue, !activeSessionID.isEmpty else {
      throw JSONRPCError.invalidResult("The ACP agent did not return a session ID.")
    }
    self.sessionID = activeSessionID

    // 3. Configure model & effort
    let strictModel = dialect.driverID == "antigravity"
    var config = newResult.objectValue?["configOptions"]?.arrayValue ?? []
    if let modelID, !modelID.isEmpty {
      switch dialect.model {
      case .setModel:
        _ = try? await rpc.call(method: "session/set_model", params: [
          "sessionId": .string(activeSessionID),
          "modelId": .string(modelID),
        ])
      case .configOption(let optionID):
        if strictModel {
          let option = config.compactMap(\.objectValue).first { $0["id"]?.stringValue == optionID || $0["category"]?.stringValue == "model" }
          let id = option?["id"]?.stringValue ?? optionID
          if option?["currentValue"]?.stringValue != modelID {
            let result = try await rpc.call(method: "session/set_config_option", params: [
              "sessionId": .string(activeSessionID), "configId": .string(id), "value": .string(modelID),
            ])
            config = result.objectValue?["configOptions"]?.arrayValue ?? []
            guard config.compactMap(\.objectValue).contains(where: {
              $0["id"]?.stringValue == id && $0["currentValue"]?.stringValue == modelID
            }) else {
              throw JSONRPCError.invalidResult("Antigravity did not confirm the selected model.")
            }
          }
        } else {
          _ = try? await rpc.call(method: "session/set_config_option", params: [
            "sessionId": .string(activeSessionID), "configId": .string(optionID), "value": .string(modelID),
          ])
        }
      case .onArgv:
        break
      }
    }

    if let effort, let effortOpt = dialect.effortOption {
      let option = config.compactMap(\.objectValue).first { $0["id"]?.stringValue == effortOpt || $0["category"]?.stringValue == "thought_level" }
      let levels = (option?["options"]?.arrayValue ?? []).flatMap { $0.objectValue?["options"]?.arrayValue ?? [$0] }
      if !strictModel || levels.contains(where: { $0.objectValue?["value"]?.stringValue == effort.rawValue }) {
        _ = try? await rpc.call(method: "session/set_config_option", params: [
          "sessionId": .string(activeSessionID),
          "configId": .string(option?["id"]?.stringValue ?? effortOpt),
          "value": .string(effort.rawValue),
        ])
      }
    }

    // 4. Send prompt
    let promptResult = try await rpc.call(method: "session/prompt", params: [
      "sessionId": .string(activeSessionID),
      "prompt": .array([.object(["type": .string("text"), "text": .string(prompt)])]),
    ])
    let stopReason = promptResult.objectValue?["stopReason"]?.stringValue ?? "end_turn"
    let text = await collected.value()
    return ACPPromptResult(sessionID: activeSessionID, text: text, stopReason: stopReason)
  }

  public func cancel() async {
    if let sessionID {
      try? await rpc.notify(method: "session/cancel", params: ["sessionId": .string(sessionID)])
    }
    await rpc.close()
  }

  private static func extractText(from update: [String: JSONValue]) -> String {
    if let content = update["content"]?.objectValue, let text = content["text"]?.stringValue {
      return text
    }
    if let text = update["text"]?.stringValue {
      return text
    }
    return ""
  }

  private static func handlePermissionRequest(
    params: [String: JSONValue],
    turnID: String,
    agentID: String,
    fenceToken: Int64,
    autonomy: AutonomyMode,
    hasTrustedOwnerIntent: Bool,
    approvalGate: ApprovalGate,
    turnStore: TurnFenceStore,
    emit: @escaping @Sendable (RuntimeWireEvent) async -> Void
  ) async -> JSONValue {
    let toolCall = params["toolCall"]?.objectValue ?? [:]
    let toolName = toolCall["title"]?.stringValue ?? toolCall["kind"]?.stringValue ?? "acp_tool"
    let args = JSONValue.object(params)
    let kindStr = (toolCall["kind"]?.stringValue ?? "").lowercased()
    let risk: ToolActionRisk = (kindStr == "read" || kindStr == "search") ? .readOnly : .externalCommit

    let options = params["options"]?.arrayValue ?? []
    let allowOptionID = options.first {
      let optKind = $0.objectValue?["kind"]?.stringValue ?? ""
      return optKind == "allow_once" || optKind == "allow_always"
    }?.objectValue?["optionId"]?.stringValue ?? "allow_once"
    let rejectOptionID = options.first {
      ($0.objectValue?["kind"]?.stringValue ?? "").contains("reject")
    }?.objectValue?["optionId"]?.stringValue ?? "reject_once"

    do {
      let evaluation = try await approvalGate.evaluate(
        turnID: turnID,
        agentID: agentID,
        toolName: toolName,
        arguments: args,
        risk: risk,
        autonomy: autonomy,
        hasTrustedOwnerIntent: hasTrustedOwnerIntent
      )

      let approved: Bool
      switch evaluation {
      case .allow:
        approved = true
      case .deny:
        approved = false
      case .requireApproval(let req):
        approved = try await approvalGate.requestAndWait(req) { promptReq in
          await emit(.approvalRequired(ApprovalPromptPayload(
            approvalID: promptReq.approvalID,
            turnID: promptReq.turnID,
            agentID: promptReq.agentID,
            toolName: promptReq.toolName,
            digest: promptReq.digest,
            summary: promptReq.summary,
            risk: promptReq.risk.rawValue
          )))
        }
      }

      if approved {
        _ = try await turnStore.withTurnLock(turnID: turnID, fenceToken: fenceToken) { true }
        return .object([
          "outcome": .object([
            "outcome": .string("selected"),
            "optionId": .string(allowOptionID),
          ]),
        ])
      }
    } catch {
      // Cancelled, stale fence, or denied -> reject safely
    }

    return .object([
      "outcome": .object([
        "outcome": .string("selected"),
        "optionId": .string(rejectOptionID),
      ]),
    ])
  }
}

private actor TextAccumulator {
  private var chunks: [String] = []
  func append(_ text: String) { chunks.append(text) }
  func value() -> String { chunks.joined() }
}
