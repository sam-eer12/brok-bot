import Darwin
import Foundation
import Testing
@testable import BrokCore
@testable import BrokEngines

private actor MockACPTransport: ACPByteTransport {
  nonisolated let incomingLines: AsyncThrowingStream<String, Error>
  private let continuation: AsyncThrowingStream<String, Error>.Continuation
  private(set) var sentLines: [String] = []
  private var promptRequestID: String?
  private let approvalGateToTrigger: ApprovalGate?
  private var triggeredApproval = false
  private let acceptsModel: Bool

  init(approvalGateToTrigger: ApprovalGate? = nil, acceptsModel: Bool = true) {
    self.approvalGateToTrigger = approvalGateToTrigger
    self.acceptsModel = acceptsModel
    var cont: AsyncThrowingStream<String, Error>.Continuation?
    self.incomingLines = AsyncThrowingStream<String, Error> { cont = $0 }
    self.continuation = cont!
  }

  func sendLine(_ line: String) async throws {
    sentLines.append(line)
    guard let data = line.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return }

    let method = obj["method"] as? String
    let id = obj["id"] as? String

    if let method, let id {
      switch method {
      case "initialize":
        emitLine(["jsonrpc": "2.0", "id": id, "result": ["protocolVersion": 1]])
      case "session/new":
        emitLine(["jsonrpc": "2.0", "id": id, "result": ["sessionId": "acp-sess-1"]])
      case "session/set_config_option":
        let params = obj["params"] as? [String: Any] ?? [:]
        let configID = params["configId"] as? String ?? ""
        let value = params["value"] as? String ?? ""
        if configID == "model", !acceptsModel {
          emitLine(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unknown model"]])
        } else {
          emitLine(["jsonrpc": "2.0", "id": id, "result": ["configOptions": [
            ["id": configID, "currentValue": value],
            ["id": "thought_level", "options": [["value": "high"]]],
          ]]])
        }
      case "session/prompt":
        promptRequestID = id
        emitLine([
          "jsonrpc": "2.0",
          "method": "session/update",
          "params": [
            "update": [
              "sessionUpdate": "agent_message_chunk",
              "content": ["text": "ACP chunk "],
            ],
          ],
        ])
        emitLine([
          "jsonrpc": "2.0",
          "id": "srv-perm-1",
          "method": "session/request_permission",
          "params": [
            "toolCall": ["title": "git_push", "kind": "edit"],
            "options": [
              ["optionId": "allow_once", "kind": "allow_once"],
              ["optionId": "reject_once", "kind": "reject_once"],
            ],
          ],
        ])
      default:
        break
      }
    } else if let id = obj["id"] as? String, id == "srv-perm-1" {
      // Finish the prompt once permission reply arrives
      emitLine([
        "jsonrpc": "2.0",
        "method": "session/update",
        "params": [
          "update": [
            "sessionUpdate": "agent_message_chunk",
            "content": ["text": "done!"],
          ],
        ],
      ])
      emitLine([
        "jsonrpc": "2.0",
        "id": promptRequestID ?? "5",
        "result": ["stopReason": "end_turn"],
      ])
    }
  }

  func close() async {
    continuation.finish()
  }

  private func emitLine(_ obj: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: obj) {
      continuation.yield(String(decoding: data, as: UTF8.self))
    }
  }
}

private final class MockHostedProcess: HostedProcessPort, @unchecked Sendable {
  private let lock = NSLock()
  private var alive = true
  private let dieOnCloseInput: Bool
  private(set) var closedInput = false
  private(set) var signals: [Int32] = []

  init(dieOnCloseInput: Bool) {
    self.dieOnCloseInput = dieOnCloseInput
  }

  var groupAlive: Bool {
    lock.lock()
    defer { lock.unlock() }
    return alive
  }

  func closeInput() {
    lock.lock()
    closedInput = true
    if dieOnCloseInput { alive = false }
    lock.unlock()
  }

  func signalGroup(_ signal: Int32) {
    lock.lock()
    signals.append(signal)
    if signal == SIGKILL { alive = false }
    lock.unlock()
  }
}

@Suite("ACP Drivers, OpenCode, Antigravity, and StopLadder")
struct ACPDriversTests {
  @Test("ACPSession executes handshake, config, streaming deltas, and ApprovalGate permission gating")
  func acpSessionHandshakeAndPermission() async throws {
    let transport = MockACPTransport()
    let gate = ApprovalGate()
    let turnStore = try TurnFenceStore(inMemory: true)
    let lease = try await turnStore.acquireTurnLease(turnID: "t-acp", threadID: "th-acp", agentID: "brok-main", prompt: "Run ACP")

    let session = ACPSession(
      transport: transport,
      dialect: AntigravityDriver.dialect,
      approvalGate: gate,
      turnStore: turnStore
    )

    let result = try await session.runTurn(
      turnID: lease.turnID,
      threadID: lease.threadID,
      agentID: lease.agentID,
      fenceToken: lease.fenceToken,
      workspacePath: "/tmp/project",
      prompt: "Push changes",
      modelID: "gemini-2.5-pro",
      effort: .high,
      autonomy: .smartTrust,
      hasTrustedOwnerIntent: true,
      emit: { event in
        if case .approvalRequired(let payload) = event {
          await gate.resolve(approvalID: payload.approvalID, decision: .approveOnce)
        }
      }
    )

    #expect(result.sessionID == "acp-sess-1")
    #expect(result.text == "ACP chunk done!")
    #expect(result.stopReason == "end_turn")

    let sent = await transport.sentLines.map { $0.replacingOccurrences(of: "\\/", with: "/") }
    #expect(sent.contains { $0.contains("\"initialize\"") })
    #expect(sent.contains { $0.contains("\"session/new\"") })
    #expect(sent.contains { $0.contains("\"thought_level\"") && $0.contains("\"high\"") })
    #expect(sent.contains { $0.contains("\"allow_once\"") })
  }

  @Test("A rejected Antigravity model never reaches session/prompt")
  func antigravityRejectedModel() async throws {
    let transport = MockACPTransport(acceptsModel: false)
    let store = try TurnFenceStore(inMemory: true)
    let turn = try await store.acquireTurnLease(turnID: "agy-rejected", threadID: "agy", agentID: "main", prompt: "Test")
    let session = ACPSession(transport: transport, dialect: AntigravityDriver.dialect, approvalGate: ApprovalGate(), turnStore: store)
    await #expect(throws: JSONRPCError.self) {
      _ = try await session.runTurn(
        turnID: turn.turnID, threadID: turn.threadID, agentID: turn.agentID, fenceToken: turn.fenceToken,
        workspacePath: "/tmp/project", prompt: "Test", modelID: "retired", effort: nil,
        autonomy: .smartTrust, hasTrustedOwnerIntent: true, emit: { _ in })
    }
    let sent = await transport.sentLines
    #expect(!sent.contains { $0.contains("session/prompt") })
    await session.cancel()
  }

  @Test("OpenCodeDriver isolates .env reads and injects BYOK config")
  func openCodeDriverConfigIsolation() throws {
    let jsonStr = OpenCodeDriver.buildConfigJSON(
      stablePrompt: "Be concise.",
      providers: ["openai": ["apiKey": "sk-test"]]
    )
    let data = Data(jsonStr.utf8)
    let parsed = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let perm = try #require(parsed["permission"] as? [String: Any])
    let readRules = try #require(perm["read"] as? [String: String])

    #expect(readRules["*.env"] == "deny")
    #expect(readRules["*.env.*"] == "deny")
    #expect(readRules["*.env.example"] == "allow")
    #expect(perm["external_directory"] as? String == "deny")

    let spec = OpenCodeDriver.launchSpec(
      configFolder: URL(fileURLWithPath: "/tmp/opencode-cfg"),
      stablePrompt: "Be concise.",
      browserMCPBinaryPath: "/usr/local/bin/brok-browser-mcp"
    )
    #expect(spec.arguments == ["acp"])
    #expect(spec.environment["OPENCODE_PURE"] == "1")
    #expect(spec.environment["OPENCODE_DISABLE_PROJECT_CONFIG"] == "1")
    #expect(spec.mcpServers.count == 1)
  }

  @Test("AntigravityDriver discovers agy, builds sandboxed launch args, and reads conversation_summaries.db")
  func antigravityDriverAndWatcher() async throws {
    let discovered = AntigravityDriver.discoverExecutable(homeDirectory: "/Users/testuser") { path in
      path == "/Users/testuser/.local/bin/agy"
    }
    #expect(discovered == "/Users/testuser/.local/bin/agy")

    let spec = AntigravityDriver.launchSpec(
      executablePath: "/Users/testuser/.local/bin/agy",
      grantedWorkspaces: ["/tmp/repo-a"],
      browserMCPBinaryPath: "/tmp/brok-browser-mcp"
    )
    #expect(spec.arguments == [
      "acp", "--stdio", "--sandbox", "--disable-telemetry", "--include-default-customizations=false", "--add-dir", "/tmp/repo-a",
    ])
    #expect(spec.environment["AGY_DISABLE_TELEMETRY"] == "1")
    #expect(spec.mcpServers.count == 1)

    // Create a temporary Antigravity conversation_summaries.db fixture
    let tempDB = FileManager.default.temporaryDirectory.appendingPathComponent("agy-summaries-\(UUID().uuidString).db")
    defer { try? FileManager.default.removeItem(at: tempDB) }

    let db = try SQLiteDatabase(url: tempDB)
    try db.executeScript("""
      CREATE TABLE conversation_summaries (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        workspace_path TEXT,
        updated_at_ms INTEGER NOT NULL
      );
      INSERT INTO conversation_summaries VALUES ('c1', 'Refactor Swift backend', '/tmp/repo-a', 5000);
      """)

    let watcher = AntigravitySessionWatcher(databaseURL: tempDB)
    let summaries = try await watcher.readSummaries()
    #expect(summaries.count == 1)
    #expect(summaries[0].id == "c1")
    #expect(summaries[0].title == "Refactor Swift backend")
  }

  @Test("StopLadder exits early on clean stdin close and escalates to SIGTERM -> SIGKILL when stubborn")
  func stopLadderEscalation() async {
    let politeProc = MockHostedProcess(dieOnCloseInput: true)
    await StopLadder.run(on: politeProc, sleep: { _ in })
    #expect(politeProc.closedInput)
    #expect(politeProc.signals.isEmpty)

    let stubbornProc = MockHostedProcess(dieOnCloseInput: false)
    await StopLadder.run(on: stubbornProc, sleep: { _ in })
    #expect(stubbornProc.closedInput)
    #expect(stubbornProc.signals == [SIGTERM, SIGKILL])
  }
}
