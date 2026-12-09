import BrokCore
import Foundation

public enum DirectEngineError: Error, LocalizedError, Sendable {
  case httpStatus(Int, body: String, retryAfterSeconds: Double?)
  case emptyResponse
  case cancelled

  public var errorDescription: String? {
    switch self {
    case .httpStatus(let code, let body, _):
      return body.isEmpty ? "Provider HTTP \(code)" : "Provider HTTP \(code): \(body)"
    case .emptyResponse:
      return "Provider returned an empty stream."
    case .cancelled:
      return "Turn was cancelled."
    }
  }

  public var isRetryableHTTP: Bool {
    if case .httpStatus(let code, _, _) = self {
      return code == 429 || (500...599).contains(code)
    }
    return false
  }
}

public struct DirectEngineRequest: Sendable {
  public var turnID: String
  public var threadID: String
  public var sessionID: String
  public var agentID: String
  public var fenceToken: Int64
  public var connection: ProviderConnection
  public var modelID: String
  public var effort: ModelEffort
  public var apiKey: String?
  public var backupRoutes: [(connection: ProviderConnection, modelID: String, effort: ModelEffort, apiKey: String?)]
  public var systemPrompt: String
  public var userPrompt: String
  public var tools: [ToolDefinition]
  public var autonomy: AutonomyMode
  public var hasTrustedOwnerIntent: Bool
  public var maxRounds: Int

  public init(
    turnID: String,
    threadID: String,
    sessionID: String,
    agentID: String,
    fenceToken: Int64,
    connection: ProviderConnection,
    modelID: String,
    effort: ModelEffort = .medium,
    apiKey: String? = nil,
    backupRoutes: [(connection: ProviderConnection, modelID: String, effort: ModelEffort, apiKey: String?)] = [],
    systemPrompt: String = "",
    userPrompt: String,
    tools: [ToolDefinition] = [],
    autonomy: AutonomyMode = .smartTrust,
    hasTrustedOwnerIntent: Bool = true,
    maxRounds: Int = 16
  ) {
    self.turnID = turnID
    self.threadID = threadID
    self.sessionID = sessionID
    self.agentID = agentID
    self.fenceToken = fenceToken
    self.connection = connection
    self.modelID = modelID
    self.effort = effort
    self.apiKey = apiKey
    self.backupRoutes = backupRoutes
    self.systemPrompt = systemPrompt
    self.userPrompt = userPrompt
    self.tools = tools
    self.autonomy = autonomy
    self.hasTrustedOwnerIntent = hasTrustedOwnerIntent
    self.maxRounds = max(1, maxRounds)
  }
}

/// Pure-Swift Multi-Wire BYOK Engine supporting OpenAI Chat/Responses and Native Anthropic `/v1/messages`.
/// Enforces pre-commit bounded retry (max 3 attempts on 429/5xx) & backup failover ONLY on round 0
/// before any external side effect or visible commit, plus mid-turn steering and idempotent usage logging.
public actor BrokDirectEngine {
  public typealias Sleeper = @Sendable (Duration) async throws -> Void

  private let transport: any HTTPTransport
  private let turnStore: TurnFenceStore
  private let usageLedger: UsageLedgerStore
  private let toolDispatcher: BrokToolDispatcher
  private let sleep: Sleeper

  public init(
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    turnStore: TurnFenceStore,
    usageLedger: UsageLedgerStore,
    toolDispatcher: BrokToolDispatcher,
    sleep: @escaping Sleeper = { try await Task.sleep(for: $0) }
  ) {
    self.transport = transport
    self.turnStore = turnStore
    self.usageLedger = usageLedger
    self.toolDispatcher = toolDispatcher
    self.sleep = sleep
  }

  public func runTurn(
    _ request: DirectEngineRequest,
    emit: @escaping @Sendable (RuntimeWireEvent) async -> Void,
    dequeueSteer: @escaping @Sendable () async -> String?
  ) async throws -> TurnExecutionResult {
    var messages: [WireMessage] = [.user(request.userPrompt)]
    var finalText = ""
    var lastStopReason = "end_turn"
    let runID = UUID().uuidString

    var activeConnection = request.connection
    var activeModelID = request.modelID
    var activeEffort = request.effort
    var activeAPIKey = request.apiKey

    for round in 0..<request.maxRounds {
      try Task.checkCancellation()

      // Inject any mid-turn steering words before calling the model
      var steeredTexts: [String] = []
      while let steer = await dequeueSteer() {
        steeredTexts.append(steer)
      }
      if !steeredTexts.isEmpty {
        messages.append(.user(steeredTexts.joined(separator: "\n")))
      }

      let roundOutput = try await executeModelRound(
        round: round,
        request: request,
        runID: runID,
        primaryRoute: (activeConnection, activeModelID, activeEffort, activeAPIKey),
        messages: messages,
        emit: emit
      )

      if let chosenRoute = roundOutput.usedRoute {
        activeConnection = chosenRoute.connection
        activeModelID = chosenRoute.modelID
        activeEffort = chosenRoute.effort
        activeAPIKey = chosenRoute.apiKey
      }

      if !roundOutput.text.isEmpty {
        finalText = roundOutput.text
      }
      lastStopReason = roundOutput.stopReason

      // Preserve assistant thinking + signature + text + tool_use blocks accurately
      var assistantBlocks: [WireContentBlock] = []
      if !roundOutput.thinkingText.isEmpty || roundOutput.thinkingSignature != nil {
        assistantBlocks.append(.thinking(text: roundOutput.thinkingText, signature: roundOutput.thinkingSignature))
      }
      if !roundOutput.text.isEmpty {
        assistantBlocks.append(.text(roundOutput.text))
      }
      for tc in roundOutput.toolCalls {
        assistantBlocks.append(.toolUse(id: tc.id, name: tc.name, input: tc.parsedArguments()))
      }
      if !assistantBlocks.isEmpty {
        messages.append(WireMessage(role: .assistant, blocks: assistantBlocks))
      }

      guard !roundOutput.toolCalls.isEmpty else {
        break
      }

      // Execute tool calls sequentially under TurnFence and ApprovalGate
      for tc in roundOutput.toolCalls {
        try Task.checkCancellation()
        await emit(.toolStarted(
          turnID: request.turnID,
          threadID: request.threadID,
          callID: tc.id,
          toolName: tc.name
        ))

        let dispatchReq = ToolDispatchRequest(
          callID: tc.id,
          toolName: tc.name,
          arguments: tc.parsedArguments(),
          turnID: request.turnID,
          threadID: request.threadID,
          sessionID: request.sessionID,
          agentID: request.agentID,
          fenceToken: request.fenceToken,
          autonomy: request.autonomy,
          hasTrustedOwnerIntent: request.hasTrustedOwnerIntent
        )

        let toolResultText = await toolDispatcher.dispatch(dispatchReq) { approvalReq in
          await emit(.approvalRequired(ApprovalPromptPayload(
            approvalID: approvalReq.approvalID,
            turnID: approvalReq.turnID,
            agentID: approvalReq.agentID,
            toolName: approvalReq.toolName,
            digest: approvalReq.digest,
            summary: approvalReq.summary,
            risk: approvalReq.risk.rawValue
          )))
        }

        await emit(.toolFinished(
          turnID: request.turnID,
          threadID: request.threadID,
          callID: tc.id,
          toolName: tc.name,
          succeeded: !toolResultText.hasPrefix("Tool error")
        ))

        messages.append(.toolResult(callID: tc.id, toolName: tc.name, content: toolResultText))
      }
    }

    var unusedSteers: [String] = []
    while let extra = await dequeueSteer() {
      unusedSteers.append(extra)
    }

    return TurnExecutionResult(
      finalText: finalText,
      stopReason: lastStopReason,
      unusedSteers: unusedSteers
    )
  }

  private typealias RouteSpec = (connection: ProviderConnection, modelID: String, effort: ModelEffort, apiKey: String?)

  private struct RoundOutput {
    var text: String
    var thinkingText: String
    var thinkingSignature: String?
    var toolCalls: [WireToolCall]
    var stopReason: String
    var usedRoute: RouteSpec?
  }

  private func executeModelRound(
    round: Int,
    request: DirectEngineRequest,
    runID: String,
    primaryRoute: RouteSpec,
    messages: [WireMessage],
    emit: @escaping @Sendable (RuntimeWireEvent) async -> Void
  ) async throws -> RoundOutput {
    let outsideStarted = (try? await turnStore.hasOutsideActionStarted(turnID: request.turnID)) ?? true
    let canFailoverOrRetry = (round == 0 && !outsideStarted)

    let candidateRoutes: [RouteSpec] = canFailoverOrRetry
      ? [primaryRoute] + request.backupRoutes
      : [primaryRoute]

    var lastError: Error = DirectEngineError.emptyResponse
    let backoffSeconds: [Double] = [1, 3, 8]

    for (routeIndex, route) in candidateRoutes.enumerated() {
      let maxAttempts = canFailoverOrRetry && routeIndex == 0 ? 3 : 1

      for attempt in 0..<maxAttempts {
        try Task.checkCancellation()
        do {
          return try await streamSingleAttempt(
            route: route,
            request: request,
            runID: runID,
            messages: messages,
            emit: emit
          )
        } catch let error as DirectEngineError where error.isRetryableHTTP && canFailoverOrRetry {
          lastError = error
          if attempt + 1 < maxAttempts {
            let delay: Double
            if case .httpStatus(_, _, let retryAfter) = error, let retryAfter {
              delay = retryAfter
            } else {
              delay = backoffSeconds[min(attempt, backoffSeconds.count - 1)]
            }
            try await sleep(.milliseconds(Int64(delay * 1000)))
            continue
          }
        } catch {
          lastError = error
          if !canFailoverOrRetry {
            throw error
          }
          break
        }
      }
    }

    throw lastError
  }

  private func streamSingleAttempt(
    route: RouteSpec,
    request: DirectEngineRequest,
    runID: String,
    messages: [WireMessage],
    emit: @escaping @Sendable (RuntimeWireEvent) async -> Void
  ) async throws -> RoundOutput {
    let urlRequest: URLRequest
    switch route.connection.wire {
    case .anthropicMessages:
      urlRequest = try AnthropicWire.buildRequest(
        baseURL: route.connection.baseURL,
        apiKey: route.apiKey ?? "",
        model: route.modelID,
        effort: route.effort,
        systemPrompt: request.systemPrompt,
        messages: messages,
        tools: route.connection.toolsEnabled ? request.tools : []
      )
    case .openaiChat, .openaiResponses:
      urlRequest = try OpenAIWire.buildRequest(
        wire: route.connection.wire,
        baseURL: route.connection.baseURL,
        apiKey: route.apiKey,
        model: route.modelID,
        effort: route.effort,
        systemPrompt: request.systemPrompt,
        messages: messages,
        tools: route.connection.toolsEnabled ? request.tools : []
      )
    }

    let response = try await transport.stream(urlRequest)
    guard (200...299).contains(response.statusCode) else {
      var errorBody = Data()
      for try await chunk in response.body {
        errorBody.append(chunk)
        if errorBody.count > 4096 { break }
      }
      let message = String(decoding: errorBody, as: UTF8.self)
      throw DirectEngineError.httpStatus(
        response.statusCode,
        body: message,
        retryAfterSeconds: response.retryAfterSeconds
      )
    }

    var sseParser = SSEParser()
    var openaiAcc = OpenAIWire.StreamAccumulator()
    var anthropicAcc = AnthropicWire.StreamAccumulator()
    var state = StreamAccumulatorState()

    for try await chunk in response.body {
      try Task.checkCancellation()
      for sse in sseParser.feed(chunk) {
        let events = route.connection.wire == .anthropicMessages
          ? anthropicAcc.consume(sse)
          : openaiAcc.consume(sse)
        for ev in events {
          if let outbound = Self.applyWireEvent(ev, to: &state, turnID: request.turnID, threadID: request.threadID) {
            await emit(outbound)
          }
        }
      }
    }

    for sse in sseParser.finish() {
      let events = route.connection.wire == .anthropicMessages
        ? anthropicAcc.consume(sse)
        : openaiAcc.consume(sse)
      for ev in events {
        if let outbound = Self.applyWireEvent(ev, to: &state, turnID: request.turnID, threadID: request.threadID) {
          await emit(outbound)
        }
      }
    }
    let trailing = route.connection.wire == .anthropicMessages ? anthropicAcc.finish() : openaiAcc.finish()
    for ev in trailing {
      if let outbound = Self.applyWireEvent(ev, to: &state, turnID: request.turnID, threadID: request.threadID) {
        await emit(outbound)
      }
    }

    // Record idempotent cost row
    let pricing = DefaultModelPricingCatalog.pricing(for: route.modelID)
    let cost = pricing.map {
      UsageLedgerStore.estimateCostUSD(
        inputTokens: state.usage.inputTokens,
        outputTokens: state.usage.outputTokens,
        cachedTokens: state.usage.cachedTokens,
        cacheWriteTokens: state.usage.cacheWriteTokens,
        pricing: $0
      )
    } ?? 0.0

    _ = try? await usageLedger.record(UsageRecord(
      requestID: UUID().uuidString,
      agentID: request.agentID,
      threadID: request.threadID,
      turnID: request.turnID,
      runID: runID,
      purpose: .primaryTurn,
      provider: route.connection.providerID,
      model: route.modelID,
      inputTokens: state.usage.inputTokens,
      outputTokens: state.usage.outputTokens,
      cachedTokens: state.usage.cachedTokens,
      costUSD: cost
    ))

    return RoundOutput(
      text: state.text,
      thinkingText: state.thinking,
      thinkingSignature: state.signature,
      toolCalls: state.toolCalls,
      stopReason: state.stopReason,
      usedRoute: route
    )
  }

  private struct StreamAccumulatorState {
    var text = ""
    var thinking = ""
    var signature: String? = nil
    var toolCalls: [WireToolCall] = []
    var usage = WireUsage()
    var stopReason = "end_turn"
  }

  private static func applyWireEvent(
    _ event: WireStreamEvent,
    to state: inout StreamAccumulatorState,
    turnID: String,
    threadID: String
  ) -> RuntimeWireEvent? {
    switch event {
    case .textDelta(let delta):
      state.text += delta
      return .textDelta(turnID: turnID, threadID: threadID, delta: delta)
    case .thinkingDelta(let delta):
      state.thinking += delta
      return .thinkingDelta(turnID: turnID, threadID: threadID, delta: delta)
    case .signatureDelta(let sig):
      state.signature = (state.signature ?? "") + sig
      return nil
    case .toolCallCompleted(let call):
      state.toolCalls.append(call)
      return nil
    case .usage(let usage):
      state.usage = usage
      return nil
    case .done(let reason):
      state.stopReason = reason
      return nil
    }
  }
}
