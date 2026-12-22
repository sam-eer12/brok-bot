import Foundation
import Network
import Testing
@testable import BrokHarness
@testable import BrokKit

/// One canned HTTP response on a loopback port, for exercising a real `URLSession` stream.
private final class OneShotServer: @unchecked Sendable {
  private let listener: NWListener
  private let queue = DispatchQueue(label: "brok.tests.one-shot")
  private let response: Data
  private(set) var requestHead = ""

  init(status: String = "200 OK", contentType: String = "text/event-stream", body: String) throws {
    listener = try NWListener(using: .tcp, on: .any)
    response = Data(("HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nConnection: close\r\n\r\n" + body).utf8)
  }

  func start() async throws -> UInt16 {
    listener.newConnectionHandler = { [weak self] connection in
      guard let self else { return }
      connection.start(queue: self.queue)
      self.receiveHead(connection, buffer: Data())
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

  private func receiveHead(_ connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, _ in
      guard let self else { return }
      let all = buffer + (data ?? Data())
      if let head = String(data: all, encoding: .utf8), head.contains("\r\n\r\n") || done {
        self.requestHead = head
        connection.send(content: self.response, completion: .contentProcessed { _ in connection.cancel() })
      } else {
        self.receiveHead(connection, buffer: all)
      }
    }
  }

  func stop() { listener.cancel() }
}

private func collect(_ stream: AsyncStream<WireEvent>) async -> [WireEvent] {
  var events: [WireEvent] = []
  for await event in stream { events.append(event) }
  return events
}

@Suite("Brok Native engine wiring")
struct BrokNativeEngineTests {
  @Test("Antigravity setup signals sign-in and reads the CLI's exact model IDs")
  func antigravitySignInAndModels() throws {
    #expect(HarnessDriver.antigravity.binaries == ["agy"])
    #expect(HarnessCommands.signsInInTerminal(.antigravity))
    #expect(HarnessDriver.antigravity.signInCommand?.hasSuffix("agy") == true)
    #expect(HarnessEnvironment.keyName(.antigravity) == "GEMINI_API_KEY")
    let signedOut = HarnessParse.antigravitySession(["code": -32000, "message": "Authentication required"])
    #expect(signedOut.auth.signedIn == false)
    #expect(signedOut.models.isEmpty)
    let failed = HarnessParse.antigravitySession(["code": -32603, "message": "Setup failed"])
    #expect(failed.auth.signedIn == nil)

    let session = try JSONSerialization.jsonObject(with: Data("""
      {"sessionId":"fixture","configOptions":[
        {"id":"model","currentValue":"model-B","options":[
          {"group":"available","options":[{"value":"model-B","name":"Model B"},{"value":"model-A","name":"Model A"}]}
        ]},
        {"id":"thought_level","currentValue":"extra","options":[{"value":"extra","name":"Extra"}]}
      ]}
      """.utf8))
    let ready = HarnessParse.antigravitySession(session)
    #expect(ready.auth.signedIn == true)
    #expect(ready.models.map(\.id) == ["model-B", "model-A"])
    #expect(ready.models.first?.isDefault == true)
    #expect(ready.models.first?.options.first?.nativeID == "thought_level")
    #expect(ready.models.last?.options.isEmpty == true)
    #expect(ready.models.allSatisfy { $0.facts == nil })

    let multimodal = HarnessParse.antigravitySession(session, supportsImages: true)
    #expect(multimodal.models.allSatisfy { $0.facts?.vision == true && ModelModality.multimodal.lists($0) })
    #expect(multimodal.models.first?.facts?.reasoning == true)
    #expect(multimodal.models.last?.facts?.reasoning == false)

    let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
    let agyProfile = AgentFileGuard.ownSetupProfile(home: home, driver: .antigravity)
    #expect(agyProfile.contains("antigravity-unified-session"))
    #expect(agyProfile.contains("login.keychain-db"))
    #expect(agyProfile.contains("antigravity-cli/mcp"))
    #expect(agyProfile.contains("antigravity-cli/plugin_bin"))
    #expect(agyProfile.contains("antigravity-cli/plugin_data"))
    let openCodeProfile = AgentFileGuard.ownSetupProfile(home: home, driver: .opencode)
    #expect(!openCodeProfile.contains("login.keychain-db"))
    #expect(!AgentFileGuard.shellProfile(home: home, library: nil).contains("login.keychain-db"))

    let agyCaps = HarnessCapabilities.base(.antigravity)
    #expect(agyCaps.canIsolateUserConfig && agyCaps.canDisableOwnWeb && agyCaps.canRestrictToReadOnly && agyCaps.canBlockShell)
    #expect(HarnessPolicy.offeredModes(driver: .antigravity, capabilities: agyCaps) == HarnessPolicy.concreteModes)
  }

  @Test("Antigravity account discovery shows models without offering unavailable ACP routes")
  func antigravityAccountCatalog() {
    let models = HarnessParse.antigravityCLIModels(
      "Warning: could not use a preference\ngemini-helium-high\tGemini Helium (High)\n"
        + "gemini-hydrogen-low\tGemini Hydrogen (Low)\ngemini-helium-high\tDuplicate\n")
    #expect(models.map(\.id) == ["gemini-helium-high", "gemini-hydrogen-low"])
    let instance = HarnessInstance(driver: .antigravity)
    var snapshot = HarnessSnapshot(instance: instance)
    snapshot.installed = true
    snapshot.signedIn = true
    snapshot.signInProblem = "Antigravity needs a Gemini API key for the guarded session."
    #expect(snapshot.antigravityAccountOnly)
    let routes = ModelRoutes.harness(instance: instance, snapshot: snapshot, found: true, hasKey: false, models: models.map(\.id))
    #expect(routes.count == 2)
    #expect(routes.allSatisfy { !$0.selectable && $0.reason == snapshot.signInProblem })
  }
  @Test("Brok Bot offers exactly Brok Native, OpenCode and Antigravity")
  func engineSet() {
    #expect(HarnessDriver.allCases == [.brok, .opencode, .antigravity])
    #expect(DriverRegistry.builtIn.map(\.cli) == [.brok, .opencode, .antigravity])
    #expect(HarnessDriver.brok.inProcess)
    #expect(!HarnessDriver.antigravity.readOnly)
    #expect(HarnessDriver.brok.signInCommand == nil)
    #expect(HarnessPolicy.fileDrivers == [.brok, .opencode, .antigravity])
  }

  @Test("New installs start on Smart Trust, not Allow all")
  func smartTrustDefault() {
    #expect(ApprovalLevel.newInstallDefault == .riskyOnly)
    #expect(ApprovalLevel.riskyOnly.title == "Smart Trust")
  }

  @Test("Antigravity launches sandboxed with telemetry off and only the task folder added")
  func antigravityArguments() {
    #expect(AntigravityDriver.arguments(folder: "/Users/me/project")
      == ["acp", "--stdio", "--sandbox", "--disable-telemetry", "--include-default-customizations=false", "--add-dir", "/Users/me/project"])
    #expect(AntigravityDriver.arguments(folder: nil)
      == ["acp", "--stdio", "--sandbox", "--disable-telemetry", "--include-default-customizations=false"])
    #expect(AntigravityDriver.arguments(folder: "relative")
      == ["acp", "--stdio", "--sandbox", "--disable-telemetry", "--include-default-customizations=false"])
  }

  @Test("Extended thinking is asked for only on a model the catalog says reasons")
  func thinkingEffort() {
    #expect(AnthropicDirectSession.effort("high", reasoning: true) == .high)
    #expect(AnthropicDirectSession.effort("high", reasoning: false) == .off)
    #expect(AnthropicDirectSession.effort(nil, reasoning: true) == .off)
    #expect(AnthropicDirectSession.effort("not-a-level", reasoning: true) == .off)
  }

  @Test("A refused request's detail never carries the API key")
  func detailRedactsKey() {
    let body = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key sk-ant-SECRET"}}"#.utf8)
    let said = AnthropicDirectSession.detail(body, hiding: "sk-ant-SECRET")
    #expect(said.contains("invalid x-api-key"))
    #expect(!said.contains("sk-ant-SECRET"))
  }

  @Test("Pictures go before the text of the first user message")
  func picturesFirst() throws {
    let body = try JSONSerialization.data(withJSONObject: [
      "model": "claude", "messages": [["role": "user", "content": [["type": "text", "text": "What is this?"]]]],
    ])
    let image: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AAAA"]]
    let out = try #require(try AnthropicDirectSession.attaching([image], to: body))
    let object = try #require(try JSONSerialization.jsonObject(with: out) as? [String: Any])
    let content = try #require((object["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
    #expect(content.map { $0["type"] as? String } == ["image", "text"])
  }

  @Test("A streamed /v1/messages reply yields text, thinking with its signature, a tool call and usage")
  func streamsAnthropicReply() async throws {
    let events = [
      #"{"type":"message_start","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":90,"output_tokens":1}}}"#,
      #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
      #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Plan it."}}"#,
      #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig-1"}}"#,
      #"{"type":"content_block_stop","index":0}"#,
      #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
      #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Opening "}}"#,
      #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"the page."}}"#,
      #"{"type":"content_block_stop","index":1}"#,
      #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"browser_open"}}"#,
      #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"url\":"}}"#,
      #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"https://example.com\"}"}}"#,
      #"{"type":"content_block_stop","index":2}"#,
      #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":42}}"#,
      #"{"type":"message_stop"}"#,
    ]
    let body = events.map { "event: x\ndata: \($0)\n\n" }.joined()
    let server = try OneShotServer(body: body)
    let port = try await server.start()
    defer { server.stop() }

    var post = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/messages")!)
    post.httpMethod = "POST"
    post.httpBody = Data("{}".utf8)
    let (wire, continuation) = AsyncStream<WireEvent>.makeStream()
    let reply = try await AnthropicDirectSession.stream(post, hiding: "key", events: continuation)
    continuation.finish()
    let seen = await collect(wire)

    #expect(reply.text == "Opening the page.")
    #expect(reply.thinking == "Plan it.")
    #expect(reply.signature == "sig-1")
    #expect(reply.stopReason == "tool_use")
    #expect(reply.calls.count == 1)
    #expect(reply.calls.first?.name == "browser_open")
    #expect(reply.calls.first?.argumentsJSON == #"{"url":"https://example.com"}"#)
    #expect(seen.contains(.text("Opening ")))
    #expect(seen.contains(.thinking("Plan it.")))
    #expect(seen.contains(.usage(input: 100, output: 42, cachedInput: 90)))
  }

  @Test("A refused stream reports the provider's status and words, without the key")
  func refusedStream() async throws {
    let server = try OneShotServer(
      status: "429 Too Many Requests", contentType: "application/json",
      body: #"{"type":"error","error":{"type":"rate_limit_error","message":"slow down sk-test"}}"#)
    let port = try await server.start()
    defer { server.stop() }
    var post = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/messages")!)
    post.httpMethod = "POST"
    let (_, continuation) = AsyncStream<WireEvent>.makeStream()
    do {
      _ = try await AnthropicDirectSession.stream(post, hiding: "sk-test", events: continuation)
      Issue.record("Expected a refusal")
    } catch DirectHTTPError.status(let status, let said, _) {
      #expect(status == 429)
      #expect(said.contains("slow down"))
      #expect(!said.contains("sk-test"))
    }
  }

  private final class RecordingProcessHost: ProcessHosting, @unchecked Sendable {
    private let lock = NSLock()
    private var spawned: [LaunchContract] = []
    var spawnCount: Int { lock.withLock { spawned.count } }

    func spawn(_ contract: LaunchContract) throws -> any HostedProcess {
      lock.withLock { spawned.append(contract) }
      throw NSError(domain: "RecordingProcessHost", code: 1, userInfo: [NSLocalizedDescriptionKey: "unexpected spawn of \(contract.executable.path)"])
    }
  }

  /// A broken in-process driver that forgets to refuse in `contract(for:network:)`, to verify
  /// `Engines.open` still refuses before `host.spawn`.
  private struct LeakyInProcessDriver: Driver {
    let cli = HarnessDriver.brok
    let cardWait: Duration = .seconds(10)

    func contract(for request: TurnRequest, network: ShellNetwork.Plan) throws -> LaunchContract {
      LaunchContract(request, arguments: [], environment: [:], expectedMode: .reports([:]), network: network)
    }

    func open(_ process: EngineProcess, contract: LaunchContract, request: TurnRequest) async throws -> any EngineSession {
      throw StopReason.signIn("missing provider")
    }

    func probe(executable: URL) async -> Readiness { .ready(version: "test") }
  }

  private func brokTurnRequest(thread: String) -> TurnRequest {
    TurnRequest(
      thread: ThreadKey(thread), cli: .brok, executable: URL(fileURLWithPath: "/Applications/Brok.app/Contents/MacOS/Brok"),
      access: .answer, prompt: TurnPrompt(stable: "", volatile: "", message: "hello", recovery: nil),
      model: nil, effort: nil, resume: nil, browser: nil, taskID: "test")
  }

  @Test("Brok Native contract refuses when no directHTTP route is attached")
  func brokNativeContractRefusesWithoutDirectHTTP() {
    let request = brokTurnRequest(thread: "helper:brok")
    do {
      _ = try BrokNativeDriver().contract(for: request, network: ShellNetwork.Plan(port: 0))
      Issue.record("Expected BrokNativeDriver.contract to refuse without a directHTTP route")
    } catch EngineRefusal.notReady(.needsSignIn(let message)) {
      #expect(message.contains("Settings"))
    } catch {
      Issue.record("Unexpected error: \(error)")
    }
  }

  @Test("Engines never spawns a subprocess for Brok Native prewarm or send without directHTTP")
  func brokNativeNeverSpawnsSubprocess() async throws {
    let host = RecordingProcessHost()
    let records = RunRecords(root: FileManager.default.temporaryDirectory.appendingPathComponent("brok-test-\(UUID().uuidString)", isDirectory: true))
    defer { records.removeAll() }
    let engines = Engines(drivers: [BrokNativeDriver()], host: host, records: records)
    let request = brokTurnRequest(thread: "helper:brok")

    try await engines.prewarm(request)
    #expect(host.spawnCount == 0)

    do {
      _ = try await engines.send(request)
      Issue.record("Expected Engines.send to refuse Brok Native without directHTTP")
    } catch EngineRefusal.notReady(.needsSignIn) {
      #expect(host.spawnCount == 0)
    }
    #expect(host.spawnCount == 0)
  }

  @Test("Engines.open blocks spawning for in-process drivers even if contract does not throw")
  func enginesOpenBlocksInProcessSpawn() async throws {
    let host = RecordingProcessHost()
    let records = RunRecords(root: FileManager.default.temporaryDirectory.appendingPathComponent("brok-test-\(UUID().uuidString)", isDirectory: true))
    defer { records.removeAll() }
    let engines = Engines(drivers: [LeakyInProcessDriver()], host: host, records: records)
    let request = brokTurnRequest(thread: "leaky:brok")

    let handle = try await engines.send(request)
    var endReason: StopReason?
    for await event in handle.events {
      if case .ended(let end) = event { endReason = end.stopReason }
    }
    if case .signIn = endReason {
      // Expected
    } else {
      Issue.record("Expected .signIn stop reason, got \(String(describing: endReason))")
    }
    #expect(host.spawnCount == 0)
  }

  @Test("Child CLI environments strip __CFBundleIdentifier so subprocesses do not inherit Brok's bundle ID")
  func stripsCFBundleIdentifier() {
    let inherited = ["__CFBundleIdentifier": "com.brokbot.mac", "HOME": "/Users/test", "PATH": "/usr/bin"]
    let filtered = AgentFileGuard.environment(inherited, driver: .opencode)
    #expect(filtered["__CFBundleIdentifier"] == nil)

    let ownSetup = OwnSetup.environment(inherited)
    #expect(ownSetup["__CFBundleIdentifier"] == nil)

    let childDefault = CredentialEnv.child(.opencode, executable: URL(fileURLWithPath: "/usr/bin/env"), person: [:], ownSetup: false, inherited: inherited)
    #expect(childDefault["__CFBundleIdentifier"] == nil)

    let childOwnSetup = CredentialEnv.child(.opencode, executable: URL(fileURLWithPath: "/usr/bin/env"), person: [:], ownSetup: true, inherited: inherited)
    #expect(childOwnSetup["__CFBundleIdentifier"] == nil)
  }
}
