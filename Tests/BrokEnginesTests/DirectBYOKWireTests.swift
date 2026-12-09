import Foundation
import Testing
@testable import BrokCore
@testable import BrokEngines

private actor MockHTTPTransport: HTTPTransport {
  struct RecordedRequest: Sendable {
    var url: URL?
    var headers: [String: String]
    var bodyString: String
  }

  private var scriptedResponses: [HTTPStreamResponse]
  private(set) var recordedRequests: [RecordedRequest] = []

  init(responses: [HTTPStreamResponse]) {
    self.scriptedResponses = responses
  }

  func stream(_ request: URLRequest) async throws -> HTTPStreamResponse {
    let bodyString = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
    recordedRequests.append(RecordedRequest(
      url: request.url,
      headers: request.allHTTPHeaderFields ?? [:],
      bodyString: bodyString
    ))
    guard !scriptedResponses.isEmpty else {
      throw URLError(.badServerResponse)
    }
    return scriptedResponses.removeFirst()
  }

  static func sseResponse(statusCode: Int = 200, headers: [String: String] = [:], body: String) -> HTTPStreamResponse {
    let data = Data(body.utf8)
    let stream = AsyncThrowingStream<Data, Error> { cont in
      cont.yield(data)
      cont.finish()
    }
    return HTTPStreamResponse(statusCode: statusCode, headers: headers, body: stream)
  }
}

@Suite("DirectBYOK Wire Protocols, Retries, Failover, and Steering")
struct DirectBYOKWireTests {
  @Test("OpenAI Chat Completions and Responses SSE parsers assemble text, thinking, tool calls, and usage")
  func openAIChatAndResponsesParsing() {
    var parser = SSEParser()
    var acc = OpenAIWire.StreamAccumulator()

    let chatFixture = """
    data: {"choices":[{"delta":{"reasoning_content":"Step 1. "}}]}

    data: {"choices":[{"delta":{"content":"Hello ","tool_calls":[{"index":0,"id":"call_1","function":{"name":"memory_find","arguments":"{\\"query\\":"}}]}}]}

    data: {"choices":[{"delta":{"content":"world","tool_calls":[{"index":0,"function":{"arguments":"\\"swift\\"}"}}]},"finish_reason":"tool_calls"}]}

    data: {"usage":{"prompt_tokens":120,"completion_tokens":30,"prompt_tokens_details":{"cached_tokens":40}}}

    data: [DONE]

    """

    let events = parser.feed(chatFixture).flatMap { acc.consume($0) } + parser.finish().flatMap { acc.consume($0) }
    #expect(events.contains(.thinkingDelta("Step 1. ")))
    #expect(events.contains(.textDelta("Hello ")))
    #expect(events.contains(.textDelta("world")))
    #expect(events.contains(.toolCallCompleted(WireToolCall(id: "call_1", name: "memory_find", argumentsJSON: "{\"query\":\"swift\"}"))))
    #expect(events.contains(.usage(WireUsage(inputTokens: 120, outputTokens: 30, cachedTokens: 40))))

    var respParser = SSEParser()
    var respAcc = OpenAIWire.StreamAccumulator()
    let responsesFixture = """
    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":"Responses OK"}

    event: response.completed
    data: {"type":"response.completed","response":{"usage":{"input_tokens":50,"output_tokens":12}}}

    """
    let respEvents = respParser.feed(responsesFixture).flatMap { respAcc.consume($0) } + respParser.finish().flatMap { respAcc.consume($0) }
    #expect(respEvents.contains(.textDelta("Responses OK")))
    #expect(respEvents.contains(.usage(WireUsage(inputTokens: 50, outputTokens: 12))))
  }

  @Test("Anthropic /v1/messages preserves thinking+signature across tool rounds and sets ephemeral cache_control")
  func anthropicMultiRoundThinkingAndCaching() async throws {
    let round1SSE = """
    event: message_start
    data: {"type":"message_start","message":{"usage":{"input_tokens":200,"cache_read_input_tokens":50,"cache_creation_input_tokens":100,"output_tokens":0}}}

    event: content_block_start
    data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Thinking deeply..."}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig_abc123"}}

    event: content_block_stop
    data: {"type":"content_block_stop","index":0}

    event: content_block_start
    data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"memory_find"}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"query\\":\\"pref\\"}"}}

    event: content_block_stop
    data: {"type":"content_block_stop","index":1}

    event: message_delta
    data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":45}}

    event: message_stop
    data: {"type":"message_stop"}

    """

    let round2SSE = """
    event: message_start
    data: {"type":"message_start","message":{"usage":{"input_tokens":260,"output_tokens":0}}}

    event: content_block_start
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Done!"}}

    event: content_block_stop
    data: {"type":"content_block_stop","index":0}

    event: message_delta
    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":10}}

    event: message_stop
    data: {"type":"message_stop"}

    """

    let transport = MockHTTPTransport(responses: [
      MockHTTPTransport.sseResponse(body: round1SSE),
      MockHTTPTransport.sseResponse(body: round2SSE),
    ])

    let turnStore = try TurnFenceStore(inMemory: true)
    let memStore = try MemoryStore(inMemory: true)
    _ = try await memStore.upsert(MemoryEntry(area: .preferences, slug: "pref-1", body: "Likes Swift."))
    let usageLedger = try UsageLedgerStore(inMemory: true)
    let dispatcher = BrokToolDispatcher(turnStore: turnStore, memoryStore: memStore)

    let lease = try await turnStore.acquireTurnLease(turnID: "t-anth", threadID: "th-anth", agentID: "brok-main", prompt: "Check pref")
    let conn = ProviderConnection(id: "anth", providerID: "anthropic", displayName: "Anthropic", wire: .anthropicMessages, baseURL: "https://api.anthropic.com")
    let tools = [ToolDefinition(name: "memory_find", serverID: "core", description: "Find memory")]

    let engine = BrokDirectEngine(transport: transport, turnStore: turnStore, usageLedger: usageLedger, toolDispatcher: dispatcher, sleep: { _ in })
    let result = try await engine.runTurn(
      DirectEngineRequest(
        turnID: lease.turnID,
        threadID: lease.threadID,
        sessionID: lease.sessionID,
        agentID: lease.agentID,
        fenceToken: lease.fenceToken,
        connection: conn,
        modelID: "claude-sonnet-4",
        effort: .medium,
        apiKey: "sk-ant-test",
        systemPrompt: "Be helpful",
        userPrompt: "Check pref",
        tools: tools
      ),
      emit: { _ in },
      dequeueSteer: { nil }
    )

    #expect(result.finalText == "Done!")
    let reqs = await transport.recordedRequests
    #expect(reqs.count == 2)
    #expect(reqs[0].headers["anthropic-version"] == "2023-06-01")
    #expect(reqs[0].bodyString.contains("\"ephemeral\""))
    // Round 2 must replay the preserved thinking + signature block
    #expect(reqs[1].bodyString.contains("Thinking deeply..."))
    #expect(reqs[1].bodyString.contains("sig_abc123"))

    let totals = try await usageLedger.totals(threadID: "th-anth")
    #expect(totals.calls == 2)
  }

  @Test("HTTP 429 retries and falls back pre-commit on round 0, but never retries after outside side effect")
  func preCommitRetryFailoverAndSideEffectLock() async throws {
    let successSSE = """
    data: {"choices":[{"delta":{"content":"Backup succeeded"},"finish_reason":"stop"}]}

    data: [DONE]

    """

    let transport = MockHTTPTransport(responses: [
      MockHTTPTransport.sseResponse(statusCode: 429, headers: ["Retry-After": "0"], body: "rate limited"),
      MockHTTPTransport.sseResponse(statusCode: 429, headers: ["Retry-After": "0"], body: "rate limited"),
      MockHTTPTransport.sseResponse(statusCode: 503, body: "unavailable"),
      MockHTTPTransport.sseResponse(statusCode: 200, body: successSSE),
    ])

    let turnStore = try TurnFenceStore(inMemory: true)
    let usageLedger = try UsageLedgerStore(inMemory: true)
    let dispatcher = BrokToolDispatcher(turnStore: turnStore)
    let lease = try await turnStore.acquireTurnLease(turnID: "t-retry", threadID: "th-retry", agentID: "brok-main", prompt: "Hi")

    let primaryConn = ProviderConnection(id: "p1", providerID: "openai", displayName: "Primary", wire: .openaiChat, baseURL: "https://api.openai.com/v1")
    let backupConn = ProviderConnection(id: "b1", providerID: "groq", displayName: "Backup", wire: .openaiChat, baseURL: "https://api.groq.com/openai/v1")

    let engine = BrokDirectEngine(transport: transport, turnStore: turnStore, usageLedger: usageLedger, toolDispatcher: dispatcher, sleep: { _ in })
    let res = try await engine.runTurn(
      DirectEngineRequest(
        turnID: lease.turnID,
        threadID: lease.threadID,
        sessionID: lease.sessionID,
        agentID: lease.agentID,
        fenceToken: lease.fenceToken,
        connection: primaryConn,
        modelID: "gpt-4o",
        apiKey: "sk-1",
        backupRoutes: [(backupConn, "llama-3.3-70b", .off, "sk-2")],
        userPrompt: "Hi"
      ),
      emit: { _ in },
      dequeueSteer: { nil }
    )

    #expect(res.finalText == "Backup succeeded")
    #expect(await transport.recordedRequests.count == 4)

    // Now verify that once outsideActionStarted is marked, 429 fails immediately without retry/failover
    let lease2 = try await turnStore.acquireTurnLease(turnID: "t-locked", threadID: "th-locked", agentID: "brok-main", prompt: "Commit")
    try await turnStore.markOutsideActionStarted(turnID: lease2.turnID, fenceToken: lease2.fenceToken)

    let lockedTransport = MockHTTPTransport(responses: [
      MockHTTPTransport.sseResponse(statusCode: 429, body: "rate limited"),
      MockHTTPTransport.sseResponse(statusCode: 200, body: successSSE),
    ])
    let lockedEngine = BrokDirectEngine(transport: lockedTransport, turnStore: turnStore, usageLedger: usageLedger, toolDispatcher: dispatcher, sleep: { _ in })

    await #expect(throws: DirectEngineError.self) {
      try await lockedEngine.runTurn(
        DirectEngineRequest(
          turnID: lease2.turnID,
          threadID: lease2.threadID,
          sessionID: lease2.sessionID,
          agentID: lease2.agentID,
          fenceToken: lease2.fenceToken,
          connection: primaryConn,
          modelID: "gpt-4o",
          backupRoutes: [(backupConn, "llama-3.3-70b", .off, "sk-2")],
          userPrompt: "Commit"
        ),
        emit: { _ in },
        dequeueSteer: { nil }
      )
    }
    #expect(await lockedTransport.recordedRequests.count == 1)
  }

  @Test("Mid-turn steering injects text on next round and hands back unused steer text at end")
  func midTurnSteering() async throws {
    let round1SSE = """
    data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_s","function":{"name":"memory_find","arguments":"{\\"query\\":\\"x\\"}"}}]},"finish_reason":"tool_calls"}]}

    data: [DONE]

    """
    let round2SSE = """
    data: {"choices":[{"delta":{"content":"Steered response"},"finish_reason":"stop"}]}

    data: [DONE]

    """

    let transport = MockHTTPTransport(responses: [
      MockHTTPTransport.sseResponse(body: round1SSE),
      MockHTTPTransport.sseResponse(body: round2SSE),
    ])
    let turnStore = try TurnFenceStore(inMemory: true)
    let memStore = try MemoryStore(inMemory: true)
    let usageLedger = try UsageLedgerStore(inMemory: true)
    let dispatcher = BrokToolDispatcher(turnStore: turnStore, memoryStore: memStore)
    let lease = try await turnStore.acquireTurnLease(turnID: "t-steer", threadID: "th-steer", agentID: "brok-main", prompt: "Start")

    let steerQueue = SteerQueue(items: [nil, "Focus on Swift 6", nil, "Unused trailing steer"])
    let conn = ProviderConnection(id: "o1", providerID: "openai", displayName: "OpenAI", wire: .openaiChat, baseURL: "https://api.openai.com/v1")

    let engine = BrokDirectEngine(transport: transport, turnStore: turnStore, usageLedger: usageLedger, toolDispatcher: dispatcher, sleep: { _ in })
    let result = try await engine.runTurn(
      DirectEngineRequest(
        turnID: lease.turnID,
        threadID: lease.threadID,
        sessionID: lease.sessionID,
        agentID: lease.agentID,
        fenceToken: lease.fenceToken,
        connection: conn,
        modelID: "gpt-4o",
        userPrompt: "Start",
        tools: [ToolDefinition(name: "memory_find", serverID: "core", description: "Find memory")]
      ),
      emit: { _ in },
      dequeueSteer: { await steerQueue.pop() }
    )

    #expect(result.finalText == "Steered response")
    let reqs = await transport.recordedRequests
    #expect(reqs[1].bodyString.contains("Focus on Swift 6"))
    #expect(result.unusedSteers == ["Unused trailing steer"])
  }
}

private actor SteerQueue {
  private var items: [String?]
  init(items: [String?]) { self.items = items }
  func pop() -> String? {
    guard !items.isEmpty else { return nil }
    return items.removeFirst()
  }
}
