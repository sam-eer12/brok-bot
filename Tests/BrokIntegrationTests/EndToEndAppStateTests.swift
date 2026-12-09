import Foundation
import Testing
@testable import BrokCore
@testable import BrokEngines
@testable import BrokUI

private actor ScriptedHTTPTransport: HTTPTransport {
  private var responses: [HTTPStreamResponse]

  init(responses: [HTTPStreamResponse]) {
    self.responses = responses
  }

  func stream(_ request: URLRequest) async throws -> HTTPStreamResponse {
    guard !responses.isEmpty else {
      throw URLError(.badServerResponse)
    }
    return responses.removeFirst()
  }

  static func sse(_ body: String) -> HTTPStreamResponse {
    let data = Data(body.utf8)
    let stream = AsyncThrowingStream<Data, Error> { cont in
      cont.yield(data)
      cont.finish()
    }
    return HTTPStreamResponse(statusCode: 200, headers: [:], body: stream)
  }
}

private actor CloudSeamMockRuntime: RuntimeBackendPort {
  nonisolated let kind: RuntimeLocationKind = .remoteCloud(URL(string: "https://cloud.brokbot.example")!)
  private var subscribers: [UUID: AsyncThrowingStream<RuntimeWireEvent, Error>.Continuation] = [:]

  nonisolated func events(for filter: EventSubscription) -> AsyncThrowingStream<RuntimeWireEvent, Error> {
    AsyncThrowingStream { cont in
      let id = UUID()
      Task { await self.add(id: id, cont: cont) }
      cont.onTermination = { [weak self] _ in
        Task { await self?.remove(id: id) }
      }
    }
  }

  private func add(id: UUID, cont: AsyncThrowingStream<RuntimeWireEvent, Error>.Continuation) {
    subscribers[id] = cont
  }

  private func remove(id: UUID) {
    subscribers.removeValue(forKey: id)
  }

  func submitTurn(_ submission: TurnSubmission) async throws -> TurnReceipt {
    for cont in subscribers.values {
      cont.yield(.turnStarted(turnID: submission.turnID, threadID: submission.threadID, agentID: submission.agentID, fenceToken: 1))
      cont.yield(.textDelta(turnID: submission.turnID, threadID: submission.threadID, delta: "Cloud hello!"))
      cont.yield(.turnCompleted(turnID: submission.turnID, threadID: submission.threadID, stopReason: "end_turn"))
    }
    return TurnReceipt(
      turnID: submission.turnID,
      threadID: submission.threadID,
      sessionID: submission.sessionID,
      fenceToken: 1,
      acceptedAtMs: 100
    )
  }

  func steerTurn(turnID: String, text: String) async throws -> SteerOutcome { .accepted }
  func stopTurn(turnID: String) async throws {}
  func resolveApproval(approvalID: String, decision: ApprovalDecision) async throws {}
  func listAgentsAndTeams() async throws -> AgentWorkspaceSnapshot {
    AgentWorkspaceSnapshot(agents: [.brokMain], teams: [], schedules: [], activeTurnIDs: [])
  }
  func mutateSchedule(_ mutation: ScheduleMutation) async throws {}
}

@Suite("End-to-End AppState, Providers, and Bundled Resources")
struct EndToEndAppStateTests {
  @Test("BrokAppState drives LocalSwiftRuntime + BrokDirectEngine with Smart Trust approval and usage tracking")
  @MainActor
  func appStateEndToEndWithSmartTrustApproval() async throws {
    let round1SSE = """
    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_ext_1","function":{"name":"mail_send","arguments":"{\\"to\\":\\"bob@example.com\\"}"}}]},"finish_reason":"tool_calls"}]}

    data: [DONE]

    """
    let round2SSE = """
    data: {"choices":[{"delta":{"content":"Email sent to Bob."},"finish_reason":"stop"}]}

    data: {"usage":{"prompt_tokens":100,"completion_tokens":20}}

    data: [DONE]

    """

    let transport = ScriptedHTTPTransport(responses: [
      ScriptedHTTPTransport.sse(round1SSE),
      ScriptedHTTPTransport.sse(round2SSE),
    ])
    let vault = InMemorySecretVault()

    let state = try BrokAppState.makeLocalDefault(
      inMemoryForTesting: true,
      httpTransport: transport,
      secretStore: vault
    )

    // Register externalCommit tool in ToolCatalog + mock handler
    if let catalog = state.toolCatalog {
      await catalog.registerTool(ToolDefinition(
        name: "mail_send",
        serverID: "mail",
        description: "Send an email",
        risk: .externalCommit
      ))
    }

    let entry = ProviderTable.entry(id: "openai")!
    try await state.addBYOKConnection(entry: entry, apiKey: "sk-test-123456", modelID: "gpt-4o")
    state.startListening()
    try await Task.sleep(for: .milliseconds(20))

    await state.sendMessage("Send Bob an email")

    // Wait for Smart Trust approval prompt to appear
    for _ in 0..<50 {
      if !state.pendingApprovals.isEmpty { break }
      try await Task.sleep(for: .milliseconds(20))
    }

    let approval = try #require(state.pendingApprovals.first)
    #expect(approval.toolName == "mail_send")
    await state.resolveApproval(id: approval.approvalID, decision: .approveOnce)

    // Wait for turn completion
    for _ in 0..<50 {
      if state.activeTurnID == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }

    #expect(state.activeTurnID == nil)
    #expect(state.pendingApprovals.isEmpty)
    #expect(state.messages.contains { $0.role == .assistant && $0.content.contains("Email sent to Bob.") })

    await state.refreshUsage()
    #expect(state.usageTotals.calls == 2)
  }

  @Test("BrokAppState runs identically over a remote cloud RuntimeBackendPort")
  @MainActor
  func appStateCloudSeamPortability() async throws {
    let cloud = CloudSeamMockRuntime()
    let state = BrokAppState(runtime: cloud)
    state.startListening()
    try await Task.sleep(for: .milliseconds(20))

    await state.sendMessage("Ping cloud")

    for _ in 0..<40 {
      if state.activeTurnID == nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }

    #expect(state.messages.contains { $0.role == .assistant && $0.content == "Cloud hello!" })
  }

  @Test("HostMacComputerProvider enforces granted workspace roots and wraps output as untrusted")
  func hostMacComputerProviderWorkspaceBoundary() async throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("brok-host-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let provider = HostMacComputerProvider(grantedRoots: [tempRoot])
    let handle = try await provider.ensureStarted(for: "brok-main")

    let ok = try await provider.runCommand(
      SandboxedCommand(executable: "/bin/echo", arguments: ["hello-sandbox"], workingDirectory: tempRoot.path),
      on: handle
    )
    #expect(ok.isExternalUntrusted)
    #expect(ok.content.contains("hello-sandbox"))

    await #expect(throws: LocalComputerError.self) {
      try await provider.runCommand(
        SandboxedCommand(executable: "/bin/echo", arguments: ["escape"], workingDirectory: "/etc"),
        on: handle
      )
    }
  }

  @Test("SandboxedArtifactHTML enforces no-network CSP and bundled PageKit/Skills load cleanly")
  func sandboxedArtifactAndBundledResources() throws {
    let wrapped = SandboxedArtifactHTML.wrap(bodyHTML: "<h1>Hello Brok</h1>", isDark: true)
    #expect(wrapped.contains("default-src 'none'"))
    #expect(wrapped.contains("<h1>Hello Brok</h1>"))

    let pageKit = BrokBundledResources.pageKitScript()
    #expect(pageKit != nil)
    #expect(pageKit!.contains("__brokPageAX"))

    let skills = BrokBundledResources.loadBundledSkills()
    #expect(skills.count >= 2)
    #expect(skills.contains { $0.name == "Research & Summarize" })
    #expect(skills.contains { $0.name == "Code Review Swarm" })
  }
}
