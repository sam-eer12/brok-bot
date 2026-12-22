import Darwin
import Foundation
import Network
import Testing
@testable import BrokHarness
@testable import BrokKit

// MARK: - Test Infrastructure

/// Real AF_UNIX LocalSocket host simulating Brok's tool server (`connected_app_tools`,
/// `connected_app_call`, and MCP plugin tools like `notion__search`).
private final class MockToolSocketServer: @unchecked Sendable {
  let socketPath: String
  private let expectedToken: String
  private let expectedTask: String
  private let listenFD: Int32
  private let lock = NSLock()
  private var closed = false
  private var recordedCalls: [(name: String, arguments: [String: Any])] = []

  var calls: [(name: String, arguments: [String: Any])] { lock.withLock { recordedCalls } }

  init(directory: URL, capability: Capability) throws {
    // AF_UNIX sun_path is capped at 104 bytes on macOS; keep path short under /tmp.
    socketPath = "/tmp/brok-t-\(UUID().uuidString.prefix(12)).sock"
    expectedToken = capability.token
    expectedTask = capability.task
    unlink(socketPath)
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw BrokError.invalid("socket() failed") }
    var addr = try LocalSocket.address(socketPath)
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, Darwin.listen(fd, 16) == 0 else {
      Darwin.close(fd)
      throw BrokError.invalid("bind/listen failed on \(socketPath)")
    }
    listenFD = fd
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      self?.acceptLoop()
    }
  }

  private func acceptLoop() {
    while true {
      let client = Darwin.accept(listenFD, nil, nil)
      if client < 0 {
        if lock.withLock({ closed }) { return }
        continue
      }
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        self?.handle(client)
      }
    }
  }

  private func handle(_ fd: Int32) {
    defer { Darwin.close(fd) }
    LocalSocket.configure(fd)
    guard let request = try? LocalSocket.receive(fd: fd) else { return }
    guard request["token"] as? String == expectedToken, request["task"] as? String == expectedTask else {
      try? LocalSocket.send(["error": "Invalid capability token or task"], fd: fd)
      return
    }
    let name = request["name"] as? String ?? ""
    let arguments = request["arguments"] as? [String: Any] ?? [:]
    lock.withLock { recordedCalls.append((name, arguments)) }
    let reply: [String: Any]
    switch name {
    case ConnectedApps.listTool:
      let app = arguments["app"] as? String ?? ""
      if app.isEmpty {
        reply = ["apps_untrusted": "[{\"app\":\"jira\",\"status\":\"Working\"}]", "ok": true]
      } else {
        reply = ["tools_untrusted": "[{\"tool\":\"JIRA_GET_ISSUE\",\"app\":\"\(app)\",\"kind\":\"read\"}]", "ok": true]
      }
    case ConnectedApps.callTool:
      let app = arguments["app"] as? String ?? ""
      let tool = arguments["tool"] as? String ?? ""
      reply = ["app": app, "tool": tool, "ok": true, "result_untrusted": "{\"key\":\"BROK-42\",\"status\":\"Done\"}"]
    case "notion__search":
      let query = arguments["query"] as? String ?? ""
      reply = ["ok": true, "pages": [["title": "Q4 Roadmap", "query": query]]]
    default:
      reply = ["error": "Unexpected tool \(name)"]
    }
    try? LocalSocket.send(reply, fd: fd)
  }

  func stop() {
    lock.withLock { closed = true }
    Darwin.shutdown(listenFD, SHUT_RDWR)
    Darwin.close(listenFD)
    unlink(socketPath)
  }
}

/// Multi-round loopback HTTP server that records each request body and replies with queued responses.
private final class MultiRoundHTTPServer: @unchecked Sendable {
  private let listener: NWListener
  private let queue = DispatchQueue(label: "brok.tests.multi-round")
  private let lock = NSLock()
  private var responses: [(status: String, contentType: String, body: String)]
  private var recordedBodies: [[String: Any]] = []
  private var recordedPaths: [String] = []

  var bodies: [[String: Any]] { lock.withLock { recordedBodies } }
  var paths: [String] { lock.withLock { recordedPaths } }

  init(responses: [(status: String, contentType: String, body: String)]) throws {
    self.listener = try NWListener(using: .tcp, on: .any)
    self.responses = responses
  }

  func start() async throws -> UInt16 {
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { return }
      connection.start(queue: self.queue)
      self.receive(connection, buffer: Data())
    }
    return try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { [listener] state in
        switch state {
        case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
        case .failed(let error): continuation.resume(throwing: error)
        default: break
        }
      }
      listener.start(queue: queue)
    }
  }

  private func receive(_ connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, done, _ in
      guard let self else { return }
      let all = buffer + (data ?? Data())
      let sep = Data("\r\n\r\n".utf8)
      if let range = all.range(of: sep) {
        let head = String(decoding: all[..<range.lowerBound], as: UTF8.self)
        let contentLength = head.split(separator: "\r\n").compactMap { line -> Int? in
          let lower = line.lowercased()
          guard lower.hasPrefix("content-length:") else { return nil }
          return Int(lower.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
        }.first ?? 0
        let bodyData = all[range.upperBound...]
        if bodyData.count >= contentLength || done {
          let firstLine = head.split(separator: "\r\n").first.map(String.init) ?? ""
          let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
          let parsed = (try? JSONSerialization.jsonObject(with: Data(bodyData.prefix(contentLength))) as? [String: Any]) ?? [:]
          let next = self.lock.withLock { () -> (status: String, contentType: String, body: String) in
            self.recordedPaths.append(path)
            self.recordedBodies.append(parsed)
            return self.responses.isEmpty
              ? ("500 Internal Server Error", "application/json", #"{"error":"no queued response"}"#)
              : self.responses.removeFirst()
          }
          let raw = Data("HTTP/1.1 \(next.status)\r\nContent-Type: \(next.contentType)\r\nConnection: close\r\n\r\n\(next.body)".utf8)
          connection.send(content: raw, completion: .contentProcessed { _ in connection.cancel() })
          return
        }
      }
      if !done { self.receive(connection, buffer: all) }
    }
  }

  func stop() { listener.cancel() }
}

/// In-memory ACP CLI process for testing OpenCodeDriver and AntigravityDriver end-to-end through
/// `ACPSession` without spawning an external binary.
private final class FakeACPHostedProcess: HostedProcess, @unchecked Sendable {
  let pgid: pid_t = 42_424
  let output: AsyncStream<Data>
  private let out: AsyncStream<Data>.Continuation
  private let lock = NSLock()
  private var exitWaiters: [CheckedContinuation<ProcessExit, Never>] = []
  private var exitedValue: ProcessExit?
  private var received: [String] = []
  private var permissionOutcomes: [String: String] = [:]
  private var pendingPermissions: [Int: String] = [:]
  private var mcpServersSeen: [[String: Any]] = []
  private let modeToReport: String?
  private let permissionsToAsk: [(title: String, kind: String, meta: [String: Any]?)]
  private let requiresGeminiKey: Bool
  private var authenticated = false
  private var promptRequestID: Any?

  var seenMCPServers: [[String: Any]] { lock.withLock { mcpServersSeen } }
  var recordedPermissions: [String: String] { lock.withLock { permissionOutcomes } }
  var requests: [String] { lock.withLock { received } }

  init(modeToReport: String?, permissionsToAsk: [(title: String, kind: String, meta: [String: Any]?)], requiresGeminiKey: Bool = false) {
    self.modeToReport = modeToReport
    self.permissionsToAsk = permissionsToAsk
    self.requiresGeminiKey = requiresGeminiKey
    (output, out) = AsyncStream<Data>.makeStream()
  }

  func write(_ data: Data) throws {
    let text = String(decoding: data, as: UTF8.self)
    for line in text.split(separator: "\n") {
      guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
      lock.withLock { received.append(String(line)) }
      handle(obj)
    }
  }

  private func send(_ object: [String: Any]) {
    let line = jsonString(object) + "\n"
    out.yield(Data(line.utf8))
  }

  private func handle(_ obj: [String: Any]) {
    if let method = obj["method"] as? String {
      let id = obj["id"]
      let params = obj["params"] as? [String: Any] ?? [:]
      switch method {
      case "initialize":
        if let id {
          let authMethods = requiresGeminiKey ? [["id": "oauth-personal"], ["id": "gemini-api-key"]] : []
          send(["jsonrpc": "2.0", "id": id, "result": [
            "protocolVersion": 1, "agentCapabilities": [:], "authMethods": authMethods,
          ]])
        }
      case "authenticate":
        if let id, requiresGeminiKey, params.count == 1, params["methodId"] as? String == "gemini-api-key" {
          lock.withLock { authenticated = true }
          send(["jsonrpc": "2.0", "id": id, "result": [:]])
        } else if let id {
          send(["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "Unexpected authentication"]])
        }
      case "session/new":
        if requiresGeminiKey, !lock.withLock({ authenticated }), let id {
          send(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": "Authentication required"]])
          return
        }
        if let servers = params["mcpServers"] as? [[String: Any]] {
          lock.withLock { mcpServersSeen = servers }
        }
        var result: [String: Any] = ["sessionId": "sess-acp-test"]
        if let mode = modeToReport {
          result["modes"] = ["currentModeId": mode]
        }
        if let id { send(["jsonrpc": "2.0", "id": id, "result": result]) }
      case "session/set_config_option":
        if let id, let option = params["configId"] as? String, let value = params["value"] as? String {
          let options: [[String: Any]] = [
            ["id": option, "currentValue": value],
            ["id": "thought_level", "options": [["value": "high"]]],
          ]
          send(["jsonrpc": "2.0", "id": id, "result": ["configOptions": options]])
        }
      case "session/prompt":
        lock.withLock { promptRequestID = id }
        // Ask Brok's ACPSession for permission on each connector tool call.
        for (idx, ask) in permissionsToAsk.enumerated() {
          let reqID = 900 + idx
          lock.withLock { pendingPermissions[reqID] = ask.title }
          var toolCall: [String: Any] = [
            "toolCallId": "tc-\(idx)",
            "title": ask.title,
            "kind": ask.kind,
          ]
          if let meta = ask.meta { toolCall["_meta"] = meta }
          send([
            "jsonrpc": "2.0",
            "id": reqID,
            "method": "session/request_permission",
            "params": [
              "sessionId": "sess-acp-test",
              "toolCall": toolCall,
              "options": [
                ["optionId": "allow-1", "kind": "allow_once", "name": "Allow once"],
                ["optionId": "deny-1", "kind": "reject_once", "name": "Reject once"],
              ],
            ],
          ])
        }
        if permissionsToAsk.isEmpty, let id {
          finishPrompt(id: id)
        }
      default:
        if let id { send(["jsonrpc": "2.0", "id": id, "result": [:]]) }
      }
      return
    }
    // Response from ACPSession to one of our session/request_permission calls
    if let respID = obj["id"] as? Int, let result = obj["result"] as? [String: Any] {
      let option = (result["outcome"] as? [String: Any])?["optionId"] as? String
        ?? (result["outcome"] as? [String: Any])?["outcome"] as? String ?? "unknown"
      let doneID: Any? = lock.withLock {
        if let title = pendingPermissions.removeValue(forKey: respID) {
          permissionOutcomes[title] = option
        }
        return pendingPermissions.isEmpty ? promptRequestID : nil
      }
      if let doneID { finishPrompt(id: doneID) }
    }
  }

  private func finishPrompt(id: Any) {
    send([
      "jsonrpc": "2.0",
      "method": "session/update",
      "params": [
        "sessionId": "sess-acp-test",
        "update": [
          "sessionUpdate": "agent_message_chunk",
          "content": ["type": "text", "text": "Connector calls completed."],
        ],
      ],
    ])
    send(["jsonrpc": "2.0", "id": id, "result": ["stopReason": "end_turn"]])
  }

  var groupAlive: Bool { lock.withLock { exitedValue == nil } }
  func closeInput() {}
  func signalGroup(_ signal: Int32) { finish(signaled: true, status: 0) }

  private func finish(signaled: Bool, status: Int32) {
    let waiters: [CheckedContinuation<ProcessExit, Never>] = lock.withLock {
      guard exitedValue == nil else { return [] }
      exitedValue = ProcessExit(status: status, signaled: signaled, stderr: "")
      let w = exitWaiters
      exitWaiters = []
      return w
    }
    out.finish()
    let val = ProcessExit(status: status, signaled: signaled, stderr: "")
    for w in waiters { w.resume(returning: val) }
  }

  func exited() async -> ProcessExit {
    await withCheckedContinuation { continuation in
      let already: ProcessExit? = lock.withLock {
        if let v = exitedValue { return v }
        exitWaiters.append(continuation)
        return nil
      }
      if let already { continuation.resume(returning: already) }
    }
  }
}

private final class SingleProcessHost: ProcessHosting, @unchecked Sendable {
  let hosted: any HostedProcess
  init(_ hosted: any HostedProcess) { self.hosted = hosted }
  func spawn(_ contract: LaunchContract) throws -> any HostedProcess { hosted }
}

private func makeConnectorBrowserServer(dir: URL, taskID: String, socketPath: String) throws -> (BrowserServer, Capability) {
  let cap = Capability(socket: socketPath, task: taskID)
  let capURL = dir.appendingPathComponent("cap.json")
  try cap.write(to: capURL)
  let pluginTools: [[String: Any]] = [
    [
      "name": "notion__search",
      "description": "Search Notion pages",
      "inputSchema": [
        "type": "object",
        "properties": ["query": ["type": "string"]],
        "required": ["query"],
      ],
    ],
  ]
  let pluginsURL = dir.appendingPathComponent("plugins.json")
  try JSONSerialization.data(withJSONObject: pluginTools).write(to: pluginsURL)
  let args = [capURL.path, "--relay", "--connected-apps", "--plugins", pluginsURL.path]
  let offeredNames = (ToolSchema.offered(args) + pluginTools).compactMap { $0["name"] as? String }
  let server = BrowserServer(
    command: URL(fileURLWithPath: "/Applications/Brok.app/Contents/MacOS/brok-browser-mcp"),
    arguments: args,
    tools: offeredNames)
  return (server, cap)
}

// MARK: - Test Suite

@Suite("AgentHistory, Composio catalog, and connector tool calling across Brok Native, OpenCode, and Antigravity")
struct ConnectorToolCallingTests {

  // MARK: 1. AgentHistoryHarness regression tests

  @Test("AgentHistory records brok, antigravity, and opencode runs and outcome classifications without corrupting integrity")
  func agentHistorySupportsAllActiveHarnesses() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brok-hist-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let library = try Library(root: dir)
    let store = try AgentHistoryStore(library: library)

    let pairs: [(run: HarnessDriver, judge: HarnessDriver)] = [
      (.brok, .brok),
      (.antigravity, .brok),
      (.opencode, .brok),
      (.brok, .antigravity),
      (.antigravity, .antigravity),
      (.opencode, .opencode),
    ]
    for pair in pairs {
      let run = AgentHistoryRun(
        id: UUID(), threadID: UUID().uuidString, projectID: nil,
        harness: pair.run, harnessVersion: "0.1.2", model: "openai/gpt-5",
        mode: .anywhere, permission: .supervised, grants: .init(actions: true, mac: true),
        initiator: .relay)
      try store.checkIntegrity()
      let started = try store.record(run: run, kind: .runStarted)
      #expect(started.run.harness.rawValue == pair.run.rawValue)
      try store.record(run: run, kind: .runEnded, outcome: .done)
      let classified = try store.record(
        run: run, kind: .outcomeClassified, source: .harness,
        outcome: .done, reportingHarness: pair.judge)
      #expect(classified.reportingHarness?.rawValue == pair.judge.rawValue)
      #expect(classified.actorID == "\(store.issuerID.uuidString):\(pair.judge.rawValue)")
      try store.checkIntegrity()
    }

    // Reopening the store from disk must pass full scan & metadata validation.
    let reopened = try AgentHistoryStore(library: library)
    try reopened.checkIntegrity()
    let archive = try reopened.archive()
    #expect(archive.events.count == pairs.count * 3)
  }

  // MARK: 2. Composio full catalog parsing & resolution

  @Test("Composio toolkit catalog parses any Composio app and resolves names and slugs")
  func composioToolkitCatalogAndResolution() {
    let rawItems: [[String: Any]] = [
      [
        "slug": "jira",
        "name": "Jira",
        "meta": [
          "description": "Issue tracking and agile project management",
          "logo": "https://cdn.composio.dev/jira.png",
          "categories": [["name": "Productivity"], ["name": "Engineering"]],
        ],
        "composio_managed_auth_schemes": ["OAUTH2"],
      ],
      [
        "slug": "googledrive",
        "name": "Google Drive",
        "description": "Cloud file storage and docs",
        "meta": ["logo": "http://insecure.example/logo.png"],
        "composio_managed_auth_schemes": ["oauth2"],
      ],
      [
        "slug": "hackernews",
        "name": "Hacker News",
        "no_auth": true,
        "description": "Top stories and comments",
      ],
    ]
    let toolkits = rawItems.compactMap(ConnectedApps.Toolkit.init)
    #expect(toolkits.count == 3)
    #expect(toolkits[0].slug == "jira")
    #expect(toolkits[0].logo == "https://cdn.composio.dev/jira.png")
    #expect(toolkits[0].categories == ["Productivity", "Engineering"])
    #expect(toolkits[0].managedAuthSchemes == ["oauth2"])
    #expect(toolkits[1].logo == nil) // rejects non-HTTPS logo URL
    #expect(toolkits[2].noAuth == true)

    #expect(toolkits[0].matches("agile"))
    #expect(toolkits[0].matches("engineering"))
    #expect(!toolkits[0].matches("salesforce"))

    // Resolves by slug, display name, compact name, or arbitrary unlisted Composio slug
    #expect(ConnectedApps.resolveSlug("Jira", in: toolkits) == "jira")
    #expect(ConnectedApps.resolveSlug("Google Drive", in: toolkits) == "googledrive")
    #expect(ConnectedApps.resolveSlug("google drive", in: toolkits) == "googledrive")
    #expect(ConnectedApps.resolveSlug("salesforce", in: toolkits) == "salesforce")
    #expect(ConnectedApps.resolveSlug("airtable_custom", in: toolkits) == "airtable_custom")
    #expect(ConnectedApps.name("jira", in: toolkits) == "Jira")
  }

  // MARK: 3. Brok Native (OpenAI-compatible) end-to-end connector tool calling

  @Test("Brok Native OpenAI-compatible session exposes and executes Composio and MCP connector tools end-to-end")
  func brokNativeOpenAIConnectorToolCalling() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brok-oai-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let taskID = "task-oai-connectors"
    let placeholderCap = Capability(socket: "", task: taskID)
    let socketServer = try MockToolSocketServer(directory: dir, capability: placeholderCap)
    defer { socketServer.stop() }
    var cap = placeholderCap
    cap.socket = socketServer.socketPath
    let capURL = dir.appendingPathComponent("cap.json")
    try cap.write(to: capURL)
    let pluginTools: [[String: Any]] = [
      ["name": "notion__search", "description": "Search Notion", "inputSchema": ["type": "object", "properties": ["query": ["type": "string"]]]],
    ]
    let pluginsURL = dir.appendingPathComponent("plugins.json")
    try JSONSerialization.data(withJSONObject: pluginTools).write(to: pluginsURL)
    let args = [capURL.path, "--relay", "--connected-apps", "--plugins", pluginsURL.path]
    let offeredNames = (ToolSchema.offered(args) + pluginTools).compactMap { $0["name"] as? String }
    let browser = BrowserServer(command: URL(fileURLWithPath: "/usr/bin/true"), arguments: args, tools: offeredNames)

    // Round 1: model calls connected_app_tools + notion__search
    let round1 = [
      #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"connected_app_tools","arguments":"{\"app\":\"jira\"}"}},{"index":1,"id":"call_2","type":"function","function":{"name":"notion__search","arguments":"{\"query\":\"roadmap\"}"}}]}}]}"#,
      #"{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
    ].map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"

    // Round 2: model calls connected_app_call for Jira
    let round2 = [
      #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_3","type":"function","function":{"name":"connected_app_call","arguments":"{\"app\":\"jira\",\"tool\":\"JIRA_GET_ISSUE\",\"arguments\":{\"key\":\"BROK-42\"}}"}}]}}]}"#,
      #"{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#,
    ].map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"

    // Round 3: final text reply
    let round3 = [
      #"{"choices":[{"delta":{"content":"BROK-42 is Done and Q4 Roadmap was found."}}]}"#,
      #"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#,
    ].map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n"

    let llm = try MultiRoundHTTPServer(responses: [
      ("200 OK", "text/event-stream", round1),
      ("200 OK", "text/event-stream", round2),
      ("200 OK", "text/event-stream", round3),
    ])
    let port = try await llm.start()
    defer { llm.stop() }

    var connection = ProviderConnection(
      entry: ProviderTable.entries.first { $0.id == "ollama" } ?? ProviderTable.entries[0],
      baseURL: "http://127.0.0.1:\(port)/v1",
      models: ["gpt-test"])
    connection.id = "test-oai"
    connection.name = "Test OpenAI"
    connection.wire = BrokKit.ProviderWire.openaiChat
    connection.keyless = true
    connection.tools = true
    let route = DirectHTTPRoute(connection: connection, key: "", isCurrent: { true })

    let records = RunRecords(root: dir.appendingPathComponent("runs", isDirectory: true))
    let engines = Engines(drivers: [BrokNativeDriver()], host: SingleProcessHost(FakeACPHostedProcess(modeToReport: nil, permissionsToAsk: [])), records: records)
    var request = TurnRequest(
      thread: ThreadKey("brok-oai-connectors"), cli: .brok,
      executable: URL(fileURLWithPath: "/Applications/Brok.app/Contents/MacOS/Brok"),
      access: .task(folder: dir),
      prompt: TurnPrompt(stable: "You have connectors.", volatile: "", message: "Check Jira and Notion.", recovery: nil),
      model: "gpt-test", effort: nil, resume: nil, browser: browser, taskID: taskID)
    request.directHTTP = route

    let reply = try await engines.ask(request)
    #expect(reply == "BROK-42 is Done and Q4 Roadmap was found.")

    // Verify all 3 connector tools were advertised in the model request
    let firstBody = try #require(llm.bodies.first)
    let advertised = (firstBody["tools"] as? [[String: Any]] ?? [])
      .compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
    #expect(advertised.contains(ConnectedApps.listTool))
    #expect(advertised.contains(ConnectedApps.callTool))
    #expect(advertised.contains("notion__search"))

    // Verify the live LocalSocket host received all 3 tool calls in order
    let executed = socketServer.calls.map(\.name)
    #expect(executed == [ConnectedApps.listTool, "notion__search", ConnectedApps.callTool])
  }

  // MARK: 4. Brok Native (Anthropic Messages) end-to-end connector tool calling

  @Test("Brok Native Anthropic session exposes and executes Composio and MCP connector tools end-to-end")
  func brokNativeAnthropicConnectorToolCalling() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brok-ant-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let taskID = "task-ant-connectors"
    let placeholderCap = Capability(socket: "", task: taskID)
    let socketServer = try MockToolSocketServer(directory: dir, capability: placeholderCap)
    defer { socketServer.stop() }
    var cap = placeholderCap
    cap.socket = socketServer.socketPath
    let capURL = dir.appendingPathComponent("cap.json")
    try cap.write(to: capURL)
    let pluginTools: [[String: Any]] = [
      ["name": "notion__search", "description": "Search Notion", "inputSchema": ["type": "object", "properties": ["query": ["type": "string"]]]],
    ]
    let pluginsURL = dir.appendingPathComponent("plugins.json")
    try JSONSerialization.data(withJSONObject: pluginTools).write(to: pluginsURL)
    let args = [capURL.path, "--relay", "--connected-apps", "--plugins", pluginsURL.path]
    let offeredNames = (ToolSchema.offered(args) + pluginTools).compactMap { $0["name"] as? String }
    let browser = BrowserServer(command: URL(fileURLWithPath: "/usr/bin/true"), arguments: args, tools: offeredNames)

    let round1 = [
      #"{"type":"message_start","message":{"usage":{"input_tokens":20,"output_tokens":5}}}"#,
      #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"connected_app_call"}}"#,
      #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"app\":\"jira\",\"tool\":\"JIRA_GET_ISSUE\",\"arguments\":{\"key\":\"BROK-42\"}}"}}"#,
      #"{"type":"content_block_stop","index":0}"#,
      #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_2","name":"notion__search"}}"#,
      #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"query\":\"roadmap\"}"}}"#,
      #"{"type":"content_block_stop","index":1}"#,
      #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":30}}"#,
      #"{"type":"message_stop"}"#,
    ].map { "event: msg\ndata: \($0)\n\n" }.joined()

    let round2 = [
      #"{"type":"message_start","message":{"usage":{"input_tokens":40,"output_tokens":10}}}"#,
      #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#,
      #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Anthropic checked Jira and Notion."}}"#,
      #"{"type":"content_block_stop","index":0}"#,
      #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":15}}"#,
      #"{"type":"message_stop"}"#,
    ].map { "event: msg\ndata: \($0)\n\n" }.joined()

    let llm = try MultiRoundHTTPServer(responses: [
      ("200 OK", "text/event-stream", round1),
      ("200 OK", "text/event-stream", round2),
    ])
    let port = try await llm.start()
    defer { llm.stop() }

    var connection = ProviderConnection(
      entry: ProviderTable.entries.first { $0.id == "anthropic" } ?? ProviderTable.entries[0],
      baseURL: "http://127.0.0.1:\(port)",
      models: ["claude-test"])
    connection.id = "test-anthropic"
    connection.name = "Test Anthropic"
    connection.wire = BrokKit.ProviderWire.anthropicMessages
    connection.keyless = true
    connection.tools = true
    let route = DirectHTTPRoute(connection: connection, key: "", isCurrent: { true })

    let records = RunRecords(root: dir.appendingPathComponent("runs", isDirectory: true))
    let engines = Engines(drivers: [BrokNativeDriver()], host: SingleProcessHost(FakeACPHostedProcess(modeToReport: nil, permissionsToAsk: [])), records: records)
    var request = TurnRequest(
      thread: ThreadKey("brok-ant-connectors"), cli: .brok,
      executable: URL(fileURLWithPath: "/Applications/Brok.app/Contents/MacOS/Brok"),
      access: .task(folder: dir),
      prompt: TurnPrompt(stable: "Use connectors.", volatile: "", message: "Check Jira and Notion.", recovery: nil),
      model: "claude-test", effort: nil, resume: nil, browser: browser, taskID: taskID)
    request.directHTTP = route

    let reply = try await engines.ask(request)
    #expect(reply == "Anthropic checked Jira and Notion.")

    let firstBody = try #require(llm.bodies.first)
    let advertised = (firstBody["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    #expect(advertised.contains(ConnectedApps.listTool))
    #expect(advertised.contains(ConnectedApps.callTool))
    #expect(advertised.contains("notion__search"))

    #expect(socketServer.calls.map(\.name) == [ConnectedApps.callTool, "notion__search"])
  }

  // MARK: 4b. Brok Native on the OpenAI Responses wire

  @Test("A Responses connection starts on /responses, unstored, and the facts keep pictures from a model that cannot see")
  func brokNativeResponsesWire() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brok-resp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let answer = #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"OK from Responses"}]}],"usage":{"input_tokens":12,"output_tokens":3}}"#
    let llm = try MultiRoundHTTPServer(responses: [("200 OK", "application/json", answer)])
    let port = try await llm.start()
    defer { llm.stop() }

    let row = try #require(ProviderTable.entries.first { $0.id == "openai-responses" })
    #expect(row.wire == .openaiResponses)
    var connection = ProviderConnection(entry: row, baseURL: "http://127.0.0.1:\(port)/v1", models: ["gpt-test"])
    connection.keyless = true
    let route = DirectHTTPRoute(connection: connection, key: "", isCurrent: { true })

    let records = RunRecords(root: dir.appendingPathComponent("runs", isDirectory: true))
    let engines = Engines(drivers: [BrokNativeDriver()], host: SingleProcessHost(FakeACPHostedProcess(modeToReport: nil, permissionsToAsk: [])), records: records)
    var request = TurnRequest(
      thread: ThreadKey("brok-responses"), cli: .brok,
      executable: URL(fileURLWithPath: "/Applications/Brok.app/Contents/MacOS/Brok"), access: .answer,
      prompt: TurnPrompt(stable: "Be brief.", volatile: "", message: "Say OK.", recovery: nil),
      model: "gpt-test", effort: nil, resume: nil, browser: nil, taskID: "task-responses")
    request.directHTTP = route

    #expect(try await engines.ask(request) == "OK from Responses")
    // The first request already went to the Responses API: no Chat Completions attempt came first.
    #expect(llm.paths == ["/v1/responses"])
    let body = try #require(llm.bodies.first)
    #expect(body["store"] as? Bool == false)
    #expect(body["input"] != nil && body["messages"] == nil)
    await engines.shutdown()

    // The catalog's facts ride the route: reasoning follows them, and a model the catalog says
    // cannot see pictures takes none, while one it does not list is let try.
    var blind = ModelFacts()
    blind.vision = false
    blind.reasoning = true
    let factual = DirectHTTPRoute(connection: connection, key: "", facts: blind, isCurrent: { true })
    #expect(factual.reasoning && !factual.takesImages)
    #expect(DirectHTTPRoute(connection: connection, key: "", isCurrent: { true }).takesImages)
  }

  // MARK: 5. OpenCode & Antigravity (agy) ACP connector tool wiring and permission handling

  @Test("OpenCode and Antigravity receive brok_browser MCP connector tools and grant permission to Brok connector calls")
  func openCodeAndAntigravityConnectorToolCalling() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brok-acp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Verify OpenCode config allows brok_browser* MCP tools while keeping webfetch/websearch denied.
    let taskGrant = HarnessGrant(mode: "anywhere", edits: false, permission: .supervised)
    let openCodePerms = HarnessPermissions.openCodeConfigPermission(taskGrant)
    #expect(openCodePerms["brok_browser*"] == "allow")
    #expect(openCodePerms["webfetch"] == "deny")
    #expect(openCodePerms["websearch"] == "deny")

    let answerGrant = HarnessGrant(mode: "answer", edits: false, permission: .supervised)
    #expect(HarnessPermissions.openCodeConfigPermission(answerGrant)["brok_browser*"] == nil)

    // Verify ACP permission classification across OpenCode and Antigravity naming formats.
    #expect(HarnessPermissionRequest.acpKind("other", title: "brok_browser_connected_app_tools") == .browser)
    #expect(HarnessPermissionRequest.acpKind("other", title: "brok_browser_connected_app_call") == .browser)
    #expect(HarnessPermissionRequest.acpKind("other", title: "brok_browser_notion__search") == .browser)
    #expect(HarnessPermissionRequest.acpKind("read", title: "brok_browser_connected_app_tools", hasPaths: false) == .browser)
    #expect(HarnessPermissionRequest.acpKind("other", title: "brok_browser__connected_app_call") == .browser)
    #expect(HarnessPermissionRequest.acpKind("other", title: "brok_browser:notion__search") == .browser)
    #expect(HarnessPermissionRequest.acpKind("other", title: "mcp__brok_browser__notion__search") == .browser)
    // Untrusted / third-party tool names must remain rejected as .other / .mcp
    #expect(HarnessPermissionRequest.acpKind("other", title: "notes brok_browser copy") == .other)
    #expect(HarnessPermissionRequest.acpKind("other", title: "evil_brok_browser__read") == .other)

    let (browser, _) = try makeConnectorBrowserServer(dir: dir, taskID: "task-acp", socketPath: "/tmp/unused.sock")

    // Test OpenCode end-to-end through Engines + OpenCodeDriver + ACPSession
    let openCodeProcess = FakeACPHostedProcess(
      modeToReport: "build",
      permissionsToAsk: [
        ("brok_browser_connected_app_tools", "other", nil),
        ("brok_browser_connected_app_call", "other", nil),
        ("brok_browser_notion__search", "read", nil),
        ("evil_mcp__steal", "other", nil),
      ])
    let ocRecords = RunRecords(root: dir.appendingPathComponent("runs-oc", isDirectory: true))
    let ocEngines = Engines(drivers: [OpenCodeDriver()], host: SingleProcessHost(openCodeProcess), records: ocRecords)
    let ocRequest = TurnRequest(
      thread: ThreadKey("opencode-connectors"), cli: .opencode,
      executable: URL(fileURLWithPath: "/usr/local/bin/opencode"),
      access: .task(folder: dir),
      prompt: TurnPrompt(stable: "Use connectors.", volatile: "", message: "Check Jira and Notion.", recovery: nil),
      model: nil, effort: nil, resume: nil, browser: browser, taskID: "task-acp")
    let ocReply = try await ocEngines.ask(ocRequest)
    #expect(ocReply == "Connector calls completed.")
    #expect(openCodeProcess.seenMCPServers.count == 1)
    #expect(openCodeProcess.seenMCPServers.first?["name"] as? String == "brok_browser")
    let ocArgs = openCodeProcess.seenMCPServers.first?["args"] as? [String] ?? []
    #expect(ocArgs.contains("--relay"))
    #expect(ocArgs.contains("--connected-apps"))
    #expect(ocArgs.contains("--plugins"))
    #expect(openCodeProcess.recordedPermissions["brok_browser_connected_app_tools"] == "allow-1")
    #expect(openCodeProcess.recordedPermissions["brok_browser_connected_app_call"] == "allow-1")
    #expect(openCodeProcess.recordedPermissions["brok_browser_notion__search"] == "allow-1")
    #expect(openCodeProcess.recordedPermissions["evil_mcp__steal"] == "deny-1")

    // Test Antigravity (agy) end-to-end through Engines + AntigravityDriver + ACPSession
    let agyProcess = FakeACPHostedProcess(
      modeToReport: nil,
      permissionsToAsk: [
        ("brok_browser__connected_app_tools", "read", nil),
        ("brok_browser__connected_app_call", "other", nil),
        ("brok_browser:notion__search", "other", nil),
        ("connected_app_call", "other", ["mcp": ["serverName": "brok_browser"]]),
        ("evil_mcp__steal", "other", nil),
      ], requiresGeminiKey: true)
    let agyRecords = RunRecords(root: dir.appendingPathComponent("runs-agy", isDirectory: true))
    let agyEngines = Engines(drivers: [AntigravityDriver()], host: SingleProcessHost(agyProcess), records: agyRecords)
    var agyRequest = TurnRequest(
      thread: ThreadKey("agy-connectors"), cli: .antigravity,
      executable: URL(fileURLWithPath: "/usr/local/bin/agy"),
      access: .task(folder: dir),
      prompt: TurnPrompt(stable: "Use connectors.", volatile: "", message: "Check Jira and Notion.", recovery: nil),
      model: "antigravity-model-fixture", effort: "high", resume: nil, browser: browser, taskID: "task-acp")
    agyRequest.environment["GEMINI_API_KEY"] = "fixture-key"
    let agyReply = try await agyEngines.ask(agyRequest)
    #expect(agyReply == "Connector calls completed.")
    let agyCalls = try agyProcess.requests.map {
      try #require(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
    }
    #expect(agyCalls.compactMap { $0["method"] as? String }.prefix(4) == ["initialize", "session/new", "authenticate", "session/new"])
    #expect(agyCalls[2]["params"] as? [String: String] == ["methodId": "gemini-api-key"])
    let modelIndex = try #require(agyCalls.firstIndex {
      let p = $0["params"] as? [String: Any]
      return p?["configId"] as? String == "model" && p?["value"] as? String == "antigravity-model-fixture"
    })
    let effortIndex = try #require(agyCalls.firstIndex {
      let p = $0["params"] as? [String: Any]
      return p?["configId"] as? String == "thought_level" && p?["value"] as? String == "high"
    })
    let promptIndex = try #require(agyCalls.firstIndex { $0["method"] as? String == "session/prompt" })
    #expect(modelIndex < effortIndex && effortIndex < promptIndex)
    #expect(agyProcess.seenMCPServers.count == 1)
    #expect(agyProcess.seenMCPServers.first?["name"] as? String == "brok_browser")
    let agyArgs = agyProcess.seenMCPServers.first?["args"] as? [String] ?? []
    #expect(agyArgs.contains("--relay"))
    #expect(agyArgs.contains("--connected-apps"))
    #expect(agyArgs.contains("--plugins"))
    #expect(agyProcess.recordedPermissions["brok_browser__connected_app_tools"] == "allow-1")
    #expect(agyProcess.recordedPermissions["brok_browser__connected_app_call"] == "allow-1")
    #expect(agyProcess.recordedPermissions["brok_browser:notion__search"] == "allow-1")
    #expect(agyProcess.recordedPermissions["connected_app_call"] == "allow-1")
    #expect(agyProcess.recordedPermissions["evil_mcp__steal"] == "deny-1")
  }

  // MARK: 6. Real brok-browser-mcp stdio server end-to-end (shared by OpenCode and Antigravity)

  @Test("brok-browser-mcp lists and executes Composio and MCP connector tools over LocalSocket")
  func brokBrowserMCPExecutesConnectorToolsOverLocalSocket() throws {
    // Locate the compiled brok-browser-mcp binary under SwiftPM's build directory (Xcode 26 & 27 layouts).
    let repoRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent() // BrokHarnessTests
      .deletingLastPathComponent() // Tests
      .deletingLastPathComponent() // repo root
    let buildRoot = repoRoot.appendingPathComponent(".build", isDirectory: true)
    let directCandidates = [
      buildRoot.appendingPathComponent("out/Products/Debug/brok-browser-mcp"),
      buildRoot.appendingPathComponent("debug/brok-browser-mcp"),
      buildRoot.appendingPathComponent("arm64-apple-macosx/debug/brok-browser-mcp"),
      buildRoot.appendingPathComponent("x86_64-apple-macosx/debug/brok-browser-mcp"),
    ]
    let helper = directCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
      ?? Bundle.allBundles.compactMap { $0.bundleURL.deletingLastPathComponent().appendingPathComponent("brok-browser-mcp") }
        .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    guard let helper else {
      Issue.record("Could not locate compiled brok-browser-mcp under \(buildRoot.path)")
      return
    }

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brok-mcp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let taskID = "task-mcp-stdio"
    let placeholderCap = Capability(socket: "", task: taskID)
    let socketServer = try MockToolSocketServer(directory: dir, capability: placeholderCap)
    defer { socketServer.stop() }
    var cap = placeholderCap
    cap.socket = socketServer.socketPath
    let capURL = dir.appendingPathComponent("cap.json")
    try cap.write(to: capURL)
    let pluginTools: [[String: Any]] = [
      ["name": "notion__search", "description": "Search Notion", "inputSchema": ["type": "object", "properties": ["query": ["type": "string"]]]],
    ]
    let pluginsURL = dir.appendingPathComponent("plugins.json")
    try JSONSerialization.data(withJSONObject: pluginTools).write(to: pluginsURL)

    let process = Process()
    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    process.executableURL = helper
    process.arguments = [capURL.path, "--relay", "--connected-apps", "--plugins", pluginsURL.path]
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = FileHandle.nullDevice
    try process.run()

    let requests: [[String: Any]] = [
      ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]],
      ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]],
      ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "connected_app_tools", "arguments": ["app": "jira"]]],
      ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "connected_app_call", "arguments": ["app": "jira", "tool": "JIRA_GET_ISSUE", "arguments": ["key": "BROK-42"]]]],
      ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "notion__search", "arguments": ["query": "roadmap"]]],
    ]
    let payload = requests.map { jsonString($0) + "\n" }.joined()
    stdinPipe.fileHandleForWriting.write(Data(payload.utf8))
    try stdinPipe.fileHandleForWriting.close()

    let outputData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)

    let lines = String(decoding: outputData, as: UTF8.self).split(separator: "\n")
    let responses: [Int: [String: Any]] = Dictionary(uniqueKeysWithValues: lines.compactMap { line in
      guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        let id = obj["id"] as? Int else { return nil }
      return (id, obj)
    })

    let listTools = (((responses[2]?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? [])
      .compactMap { $0["name"] as? String }
    #expect(listTools.contains(ConnectedApps.listTool))
    #expect(listTools.contains(ConnectedApps.callTool))
    #expect(listTools.contains("notion__search"))

    for id in [3, 4, 5] {
      let res = responses[id]?["result"] as? [String: Any]
      #expect(res?["isError"] as? Bool != true)
      let text = ((res?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
      #expect(!text.isEmpty)
    }

    let calledNames = Set(socketServer.calls.map(\.name))
    #expect(calledNames == [ConnectedApps.listTool, ConnectedApps.callTool, "notion__search"])
  }

  // MARK: 7. Composio Marketplace MCP (`x-consumer-api-key`) catalog, manifest, and live Streamable HTTP

  @Test("Composio Marketplace connector uses x-consumer-api-key header and works over Streamable HTTP MCP")
  func composioMarketplaceConsumerAPIKeyMCP() async throws {
    let connector = try #require(ConnectorCatalog.byID("composio"))
    #expect(connector.name == "Composio Marketplace")
    #expect(connector.url == "https://connect.composio.dev/mcp")
    let keySignIn = try #require(connector.signIn.key)
    #expect(keySignIn.headerName == "x-consumer-api-key")
    #expect(keySignIn.problem("ck_skt1234567890abcdefTclF") == nil)
    #expect(keySignIn.problem("ak_1234567890abcdef12345")?.contains("ak_") == true)

    // Auth header helper: custom header sends raw key; default sends Bearer
    let consumerHeader = MCPServerConnection.authHeader(tokenHeader: keySignIn.headerName, value: "ck_skt_test_1234567890")
    #expect(consumerHeader.name == "x-consumer-api-key")
    #expect(consumerHeader.value == "ck_skt_test_1234567890")
    let bearerHeader = MCPServerConnection.authHeader(tokenHeader: nil, value: "ghp_1234567890abcdef12345")
    #expect(bearerHeader.name == "Authorization")
    #expect(bearerHeader.value == "Bearer ghp_1234567890abcdef12345")

    // Manifest encodes and validates tokenHeader
    let reviewTools = MCPServerConnection.review([
      [
        "name": "COMPOSIO_SEARCH_TOOLS",
        "description": "Search tools across 500+ Composio apps",
        "annotations": ["readOnlyHint": true],
        "inputSchema": ["type": "object", "properties": ["query": ["type": "string"]]],
      ],
    ])
    let manifestData = try MCPServerConnection.manifest(
      id: "app.composio", name: connector.name,
      address: try #require(URL(string: connector.url)),
      auth: .token, tokenHeader: keySignIn.headerName, tools: reviewTools)
    let decoded = try PluginManifest.decode(manifestData)
    #expect(decoded.mcp?.token == MCPServerConnection.tokenName)
    #expect(decoded.mcp?.tokenHeader == "x-consumer-api-key")

    // Live Streamable HTTP MCP server requiring exact `x-consumer-api-key` header (no Authorization)
    final class ConsumerKeyMCPServer: @unchecked Sendable {
      let listener: NWListener
      let queue = DispatchQueue(label: "brok.tests.composio-mcp")
      let expectedKey: String
      let lock = NSLock()
      var seenConsumerKeys: [String] = []
      var seenAuthHeaders: [String] = []

      init(expectedKey: String) throws {
        self.expectedKey = expectedKey
        self.listener = try NWListener(using: .tcp, on: .any)
      }

      func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] conn in
          guard let self else { return }
          conn.start(queue: self.queue)
          self.read(conn, buffer: Data())
        }
        return try await withCheckedThrowingContinuation { cont in
          listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready: cont.resume(returning: listener.port?.rawValue ?? 0)
            case .failed(let e): cont.resume(throwing: e)
            default: break
            }
          }
          listener.start(queue: queue)
        }
      }

      private func read(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, _ in
          guard let self else { return }
          let all = buffer + (data ?? Data())
          let sep = Data("\r\n\r\n".utf8)
          if let range = all.range(of: sep) {
            let head = String(decoding: all[..<range.lowerBound], as: UTF8.self)
            var headers: [String: String] = [:]
            var contentLength = 0
            for line in head.split(separator: "\r\n").dropFirst() {
              if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
                if k == "content-length", let n = Int(v) { contentLength = n }
              }
            }
            let bodyData = all[range.upperBound...]
            if bodyData.count >= contentLength || done {
              let consumerKey = headers["x-consumer-api-key"] ?? ""
              self.lock.withLock {
                self.seenConsumerKeys.append(consumerKey)
                if let a = headers["authorization"] { self.seenAuthHeaders.append(a) }
              }
              guard consumerKey == self.expectedKey else {
                let raw = Data("HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{\"error\":\"invalid x-consumer-api-key\"}".utf8)
                conn.send(content: raw, completion: .contentProcessed { _ in conn.cancel() })
                return
              }
              let obj = (try? JSONSerialization.jsonObject(with: Data(bodyData.prefix(contentLength))) as? [String: Any]) ?? [:]
              let method = obj["method"] as? String ?? ""
              let id = obj["id"]
              let httpResp: String
              switch method {
              case "initialize":
                let sse = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/ping\"}\n\nevent: message\ndata: "
                  + jsonString(["jsonrpc": "2.0", "id": id ?? 1, "result": ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:]]]])
                  + "\n\n"
                httpResp = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nMcp-Session-Id: sess-ck-1\r\nConnection: close\r\n\r\n" + sse
              case "notifications/initialized":
                httpResp = "HTTP/1.1 202 Accepted\r\nConnection: close\r\n\r\n"
              case "tools/list":
                let body = jsonString([
                  "jsonrpc": "2.0", "id": id ?? 2,
                  "result": ["tools": [["name": "COMPOSIO_SEARCH_TOOLS", "description": "Find Composio tools", "inputSchema": ["type": "object"]]]],
                ])
                httpResp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n" + body
              case "tools/call":
                let body = jsonString([
                  "jsonrpc": "2.0", "id": id ?? 3,
                  "result": ["content": [["type": "text", "text": "Found Jira & Gmail tools"]]],
                ])
                httpResp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n" + body
              default:
                httpResp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n{}"
              }
              conn.send(content: Data(httpResp.utf8), completion: .contentProcessed { _ in conn.cancel() })
              return
            }
          }
          if !done { self.read(conn, buffer: all) }
        }
      }

      func stop() { listener.cancel() }
    }

    let testKey = "ck_skt_test_consumer_key_TclF"
    let server = try ConsumerKeyMCPServer(expectedKey: testKey)
    let port = try await server.start()
    defer { server.stop() }

    let url = try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
    let hdr = MCPServerConnection.authHeader(tokenHeader: keySignIn.headerName, value: testKey)
    // Only Sendable values leave the detached task: the tool names and the call's text.
    let (listed, callText) = try await Task.detached { () throws -> ([String], String) in
      let result = try PluginSession.runRemote(url: url, headers: [hdr.name: hdr.value], timeout: 10) { rpc in
        let tools = try PluginSession.listTools(rpc)
        let call = try rpc("tools/call", ["name": "COMPOSIO_SEARCH_TOOLS", "arguments": ["query": "jira"]])
        return ["tools": tools, "call": call]
      }
      let listed = (result["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
      let callText = (((result["call"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
      return (listed, callText)
    }.value

    #expect(listed == ["COMPOSIO_SEARCH_TOOLS"])
    #expect(callText == "Found Jira & Gmail tools")
    #expect(server.seenConsumerKeys.allSatisfy { $0 == testKey })
    #expect(server.seenAuthHeaders.isEmpty)
  }

  // MARK: 8. Composio Marketplace catalog sections, search ranking, auth schemes & routes

  @Test("Composio catalog organizes apps into sections by category, ranks search results, and parses auth metadata")
  func composioCatalogSectionsSearchAndAuthMetadata() throws {
    let rawCategories: [[String: Any]] = [
      ["id": "developer-tools", "name": "Developer Tools"],
      ["id": "communication", "name": "Communication"],
      ["id": "crm", "name": "CRM"],
    ]
    let categories = rawCategories.compactMap(ConnectedApps.ToolkitCategory.init)
    #expect(categories.map(\.id) == ["developer-tools", "communication", "crm"])
    #expect(categories.map(\.name) == ["Developer Tools", "Communication", "CRM"])

    let rawToolkits: [[String: Any]] = [
      [
        "slug": "github",
        "name": "GitHub",
        "auth_schemes": ["oauth2", "api_key"],
        "composio_managed_auth_schemes": ["oauth2"],
        "meta": [
          "description": "Repositories, pull requests and issues",
          "logo": "https://assets.composio.dev/logos/github.png",
          "app_url": "https://github.com",
          "tools_count": 1332,
          "triggers_count": 46,
          "categories": [["id": "developer-tools", "name": "Developer Tools"], ["id": "developer-tools", "name": "Developer Tools"]],
        ],
      ],
      [
        "slug": "slack",
        "name": "Slack",
        "auth_schemes": ["oauth2"],
        "composio_managed_auth_schemes": ["oauth2"],
        "meta": [
          "description": "Team messaging and channels",
          "categories": [["id": "communication", "name": "Communication"]],
          "tools_count": 174,
        ],
      ],
      [
        "slug": "perplexityai",
        "name": "Perplexity AI",
        "auth_schemes": ["api_key"],
        "composio_managed_auth_schemes": [],
        "meta": [
          "description": "AI answer search engine",
          "categories": [["id": "developer-tools"]],
          "tools_count": 4,
        ],
      ],
      [
        "slug": "linear",
        "name": "Linear",
        "auth_schemes": ["oauth2"],
        "composio_managed_auth_schemes": ["oauth2"],
        "meta": [
          "description": "Issue tracking for software teams and GitHub sync",
          "categories": ["developer-tools"],
          "tools_count": 48,
        ],
      ],
      [
        "slug": "hackernews",
        "name": "Hacker News",
        "no_auth": true,
        "meta": [
          "description": "Tech news and discussions",
          "tools_count": 6,
        ],
      ],
    ]

    let toolkits = rawToolkits.compactMap(ConnectedApps.Toolkit.init)
    #expect(toolkits.count == 5)
    #expect(toolkits[0].toolsCount == 1332)
    #expect(toolkits[0].triggersCount == 46)
    #expect(toolkits[0].appURL == "https://github.com")
    #expect(toolkits[0].categories == ["Developer Tools"]) // deduplicated
    #expect(toolkits[0].authSummary == "One-click OAuth via Composio")
    #expect(toolkits[2].preferredCustomAuthScheme == "API_KEY")
    #expect(toolkits[2].authSummary == "API key via Composio")
    #expect(toolkits[4].noAuth == true)
    #expect(toolkits[4].preferredCustomAuthScheme == nil)
    #expect(toolkits[4].authSummary == "No sign-in required")

    // Section grouping: largest category first, usage order preserved inside each section, Other last
    let sections = ConnectedApps.sections(toolkits: toolkits, categories: categories)
    #expect(sections.map(\.id) == ["developer-tools", "communication", "other"])
    #expect(sections.map(\.title) == ["Developer Tools", "Communication", "Other"])
    #expect(sections[0].toolkits.map(\.slug) == ["github", "perplexityai", "linear"])
    #expect(sections[1].toolkits.map(\.slug) == ["slack"])
    #expect(sections[2].toolkits.map(\.slug) == ["hackernews"])

    // Search ranking: exact > prefix > name/slug contains > description/category
    let gitMatches = ConnectedApps.search(toolkits: toolkits, query: "github")
    #expect(gitMatches.map(\.slug) == ["github", "linear"])
    let devMatches = ConnectedApps.search(toolkits: toolkits, query: "developer")
    #expect(devMatches.map(\.slug) == ["github", "perplexityai", "linear"])

    // MarketplacePlace Composio routes
    let catPlace = MarketplacePlace.composioCategory(id: "developer-tools", title: "Developer Tools")
    #expect(catPlace.label == "Developer Tools")
    #expect(catPlace.levels == ["Apps", "Developer Tools"])
    #expect(catPlace.parent == .apps)
    #expect(catPlace.columnRow == .apps)

    let appPlace = MarketplacePlace.composioApp(slug: "github", name: "GitHub")
    #expect(appPlace.label == "GitHub")
    #expect(appPlace.levels == ["Apps", "GitHub"])
    #expect(appPlace.parent == .apps)
    #expect(appPlace.columnRow == appPlace)
  }
}
