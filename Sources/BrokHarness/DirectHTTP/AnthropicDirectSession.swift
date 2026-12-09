import BrokCore
import BrokEngines
import BrokKit
import Foundation

/// Brok Native on an Anthropic-wire connection: `POST /v1/messages` from Brok's own process, with
/// BrokEngines' `AnthropicWire` (streaming SSE, tool use, extended thinking with signatures kept
/// across tool rounds, ephemeral prompt caching on the system prompt and tools). No CLI runs and
/// the key never leaves this request. Tools are the task's granted tools (`DirectHTTPTools`),
/// exactly as on the OpenAI-compatible session.
actor AnthropicDirectSession: EngineSession {
  nonisolated let mode: VerifiedMode
  nonisolated let reusable = false
  nonisolated let steers = true
  nonisolated let wire: AsyncStream<WireEvent>
  private let events: AsyncStream<WireEvent>.Continuation
  private let route: DirectHTTPRoute
  private let beginTool: @Sendable (String, String, String) async -> Bool
  private var work: Task<Void, Never>?
  private var stopped = false
  private var ended = false
  private var waiting: [(text: String, taken: CheckedContinuation<SteerOutcome, Never>)] = []
  private var inFlight: [(text: String, taken: CheckedContinuation<SteerOutcome, Never>)] = []

  private static let idle = 120
  private static let maxRounds = 64
  private static let maxToolCalls = 200

  init(route: DirectHTTPRoute, beginTool: @escaping @Sendable (String, String, String) async -> Bool) {
    self.route = route
    self.beginTool = beginTool
    mode = ModeCheck.hostedToolsOnly()
    (wire, events) = AsyncStream.makeStream()
  }

  func steer(_ text: String) async -> SteerOutcome {
    guard work != nil, !ended else { return .handedBack(text) }
    return await withCheckedContinuation { waiting.append((text, $0)) }
  }

  private func handBackWords() {
    ended = true
    for words in inFlight + waiting { words.taken.resume(returning: .handedBack(words.text)) }
    inFlight = []
    waiting = []
  }

  func cancel() {
    stopped = true
    work?.cancel()
    handBackWords()
    events.finish()
  }

  func send(_ prompt: TurnPrompt, request: TurnRequest) async throws {
    guard !stopped, work == nil else { return }
    work = Task {
      events.yield(.accepted)
      do {
        let end = try await run(prompt, request: request)
        if !Task.isCancelled { events.yield(.turnDone(end)) }
      } catch {
        if !Task.isCancelled {
          let silent = (error as? URLError)?.code == .timedOut
          let message = (error as? DirectHTTPError)?.errorDescription
            ?? (silent ? "The provider sent nothing for \(Self.idle) seconds." : "The provider connection was interrupted.")
          events.yield(.failed(message))
        }
      }
      handBackWords()
      events.finish()
    }
  }

  private func checkConnection() async throws {
    guard await route.isCurrent() else { throw DirectHTTPError.invalid("The provider connection changed. Send a new turn.") }
    try Task.checkCancellation()
  }

  /// The thinking budget for the turn's effort, only on a model the catalog says reasons.
  static func effort(_ requested: String?, reasoning: Bool) -> ModelEffort {
    guard reasoning, let requested, let effort = ModelEffort(rawValue: requested.lowercased()) else { return .off }
    return effort
  }

  private func run(_ prompt: TurnPrompt, request: TurnRequest) async throws -> StopReason {
    guard let model = request.model, !model.isEmpty, prompt.command == nil else {
      throw DirectHTTPError.invalid("Select a provider model and send a message.")
    }
    let c = route.connection
    if let reason = ProviderAddress.check(c.baseURL, place: .thisMac, keyless: c.keyless) {
      throw DirectHTTPError.invalid(reason)
    }
    let tools = try DirectHTTPTools(request: request, enabled: c.tools != false)
    let definitions: [ToolDefinition] = tools.definitions.compactMap { row in
      guard let function = row["function"] as? [String: Any], let name = function["name"] as? String else { return nil }
      let schema = function["parameters"].flatMap(JSONValue.fromFoundation) ?? .object(["type": .string("object")])
      return ToolDefinition(name: name, serverID: "brok", description: function["description"] as? String ?? "", inputSchema: schema)
    }
    var system = DirectHTTPSession.system(prompt.stable, connection: c.id, model: model)
    if let schema = request.schema {
      system += (system.isEmpty ? "" : "\n\n") + "Reply with only one JSON value that matches this JSON Schema, and nothing else:\n" + schema
    }
    let text = [prompt.volatile, prompt.recovery ?? prompt.message].filter { !$0.isEmpty }.joined(separator: "\n\n")
    let images = try Self.imageBlocks(request.images, allowed: c.images != false)
    var messages: [WireMessage] = [.user(text)]
    var effort = Self.effort(request.effort, reasoning: route.reasoning)
    var offerTools = !definitions.isEmpty
    var handled = Set<String>()
    var toolCount = 0
    var said = false
    var busyTries = 0

    for round in 0..<Self.maxRounds {
      try Task.checkCancellation()
      try await checkConnection()
      for words in waiting { messages.append(.user(words.text)) }
      inFlight = waiting
      waiting = []

      func ask() async throws -> Reply {
        while true {
          try await checkConnection()
          var post = try AnthropicWire.buildRequest(
            baseURL: c.baseURL, apiKey: route.key, model: model, effort: effort, systemPrompt: system,
            messages: messages, tools: offerTools ? definitions : [], timeoutSeconds: TimeInterval(Self.idle))
          if !c.isOfficialAnthropic, !c.keyless { post.setValue("Bearer " + route.key, forHTTPHeaderField: "Authorization") }
          if c.keyless { post.setValue(nil, forHTTPHeaderField: "x-api-key") }
          if round == 0, !images.isEmpty { post.httpBody = try Self.attaching(images, to: post.httpBody) }
          guard (post.httpBody?.count ?? 0) <= 32_000_000 else {
            throw DirectHTTPError.invalid("The conversation exceeds the provider request limit.")
          }
          do {
            return try await Self.stream(post, hiding: route.key, events: events)
          } catch DirectHTTPError.status(let status, _, let after)
            where round == 0 && busyTries < 3 && (status == 429 || status == 529 || status >= 500) && (after ?? 0) <= 30 {
            // Nothing has run or reached the person yet, so the same request can go again.
            let wait = max(0, after ?? [1, 3, 8][busyTries])
            busyTries += 1
            events.yield(.notice("The provider is busy (HTTP \(status)). Brok is asking again."))
            try await Task.sleep(for: .seconds(wait))
          } catch DirectHTTPError.status(let status, let said, _) where round == 0 && [400, 422].contains(status) {
            // Nothing ran on a refused request, so one changed resend is safe.
            let words = said.lowercased()
            if effort != .off, words.contains("thinking") || words.contains("budget_tokens") {
              effort = .off
              events.yield(.notice("This model does not take extended thinking, so Brok asked it without."))
            } else if offerTools, words.contains("tool") {
              offerTools = false
              events.yield(.notice("This model does not take tools, so Brok asked it without them."))
            } else {
              throw DirectHTTPError.status(status, said)
            }
          }
        }
      }

      let reply = try await ask()
      if !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { said = true }
      for words in inFlight { words.taken.resume(returning: .steered) }
      inFlight = []
      try Task.checkCancellation()
      if reply.calls.isEmpty {
        switch reply.stopReason {
        case "max_tokens": return .maxTokens
        case "refusal": return .refusal
        default: return .endTurn
        }
      }
      toolCount += reply.calls.count
      guard toolCount <= Self.maxToolCalls else {
        throw DirectHTTPError.invalid("The provider reached the limit of \(Self.maxToolCalls) tool calls in this turn.")
      }
      guard offerTools else { throw DirectHTTPError.invalid("The provider called a tool after tools were disabled.") }
      // Validate the whole batch before allowing its first side effect.
      var inReply = Set<String>()
      for call in reply.calls {
        guard tools.names.contains(call.name) else { throw DirectHTTPError.invalid("The provider requested an unavailable tool.") }
        guard inReply.insert(call.id).inserted, !handled.contains(call.id) else {
          throw DirectHTTPError.invalid("The provider repeated a tool call.")
        }
      }
      handled.formUnion(inReply)
      var blocks: [WireContentBlock] = []
      if !reply.thinking.isEmpty || reply.signature != nil {
        blocks.append(.thinking(text: reply.thinking, signature: reply.signature))
      }
      if !reply.text.isEmpty { blocks.append(.text(reply.text)) }
      blocks += reply.calls.map { .toolUse(id: $0.id, name: $0.name, input: $0.parsedArguments()) }
      messages.append(WireMessage(role: .assistant, blocks: blocks))

      for offered in reply.calls {
        let call = try tools.resolved(DirectHTTPCall(id: offered.id, name: offered.name, arguments: offered.argumentsJSON))
        try Task.checkCancellation()
        try await checkConnection()
        guard await beginTool(call.id, call.name, call.arguments) else { throw CancellationError() }
        try Task.checkCancellation()
        let result = try await tools.call(call)
        try Task.checkCancellation()
        events.yield(.toolEnded(id: call.id, result: result.failed ? .failed : .ok))
        messages.append(WireMessage(role: .tool, blocks: [.text(result.text)], toolCallID: offered.id, toolName: offered.name))
        if Machine.isFinish(call.name), !result.failed {
          if !said, let summary = DirectHTTPSession.finishSummary(call.arguments) { events.yield(.text(summary)) }
          return .endTurn
        }
      }
      if round < Self.maxRounds - 1 { events.yield(.newMessage) }
    }
    throw DirectHTTPError.invalid("The provider reached the limit of \(Self.maxRounds) model rounds in this turn.")
  }

  // MARK: One streamed request

  struct Reply {
    var text = ""
    var thinking = ""
    var signature: String?
    var calls: [WireToolCall] = []
    var stopReason = "end_turn"
  }

  /// Reads one `/v1/messages` stream. Each `data:` line is one complete event (Anthropic sends its
  /// JSON on one line, with its `type` inside), so blank-line framing is not needed.
  static func stream(_ post: URLRequest, hiding secret: String, events: AsyncStream<WireEvent>.Continuation) async throws -> Reply {
    let session = EphemeralHTTP.session(resourceTimeout: 1_800)
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: post)
    let http = response as? HTTPURLResponse
    let status = http?.statusCode ?? 0
    guard status == 200 else {
      var body = Data()
      for try await byte in bytes {
        body.append(byte)
        if body.count >= 64_000 { break }
      }
      let after = (http?.value(forHTTPHeaderField: "retry-after")).flatMap(Double.init)
      throw DirectHTTPError.status(status, detail(body, hiding: secret), retryAfter: after)
    }
    var accumulator = AnthropicWire.StreamAccumulator()
    var reply = Reply()
    var finished = false
    func apply(_ produced: [WireStreamEvent]) {
      for event in produced {
        switch event {
        case .textDelta(let part):
          reply.text += part
          events.yield(.text(part))
        case .thinkingDelta(let part):
          reply.thinking += part
          events.yield(.thinking(part))
        case .signatureDelta(let part):
          reply.signature = (reply.signature ?? "") + part
        case .toolCallCompleted(let call):
          reply.calls.append(call)
        case .usage(let usage):
          events.yield(.usage(input: usage.inputTokens + usage.cachedTokens + usage.cacheWriteTokens,
                              output: usage.outputTokens, cachedInput: usage.cachedTokens))
        case .done(let reason):
          reply.stopReason = reason
          finished = true
        }
      }
    }
    for try await line in bytes.lines {
      try Task.checkCancellation()
      guard line.hasPrefix("data:") else { continue }
      let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
      if payload.contains("\"type\":\"error\"") || payload.contains("\"type\": \"error\"") {
        throw DirectHTTPError.status(529, detail(Data(payload.utf8), hiding: secret))
      }
      apply(accumulator.consume(SSEEvent(data: payload)))
      if finished { break }
    }
    if !finished {
      guard !reply.text.isEmpty || !reply.calls.isEmpty else { throw DirectHTTPError.invalid("The provider ended the reply early.") }
      apply(accumulator.finish())
    }
    return reply
  }

  /// The host's own words for a refused request, short and with the key removed.
  static func detail(_ body: Data, hiding secret: String) -> String {
    var said = String(decoding: body, as: UTF8.self)
    if let frame = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
      said = (frame["error"] as? [String: Any])?["message"] as? String ?? frame["message"] as? String ?? ""
    } else if said.contains("<html") || said.contains("<!DOCTYPE") {
      said = ""
    }
    if !secret.isEmpty { said = said.replacingOccurrences(of: secret, with: "[key]") }
    return AgentPrivacy.redact(said.split(whereSeparator: \.isWhitespace).joined(separator: " "), limit: 300)
  }

  // MARK: Pictures

  /// Anthropic image blocks for the first message: at most three, 8 MB each.
  static func imageBlocks(_ urls: [URL], allowed: Bool) throws -> [[String: Any]] {
    guard !urls.isEmpty else { return [] }
    guard allowed, urls.count <= 3 else { throw DirectHTTPError.invalid("This connection cannot take these images.") }
    return try urls.map { url in
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard data.count <= 8_000_000 else { throw DirectHTTPError.invalid("The attached image is too large.") }
      let mime = data.starts(with: [0xff, 0xd8]) ? "image/jpeg" : "image/png"
      return ["type": "image", "source": ["type": "base64", "media_type": mime, "data": data.base64EncodedString()]]
    }
  }

  /// Puts the pictures before the text of the request's first user message.
  static func attaching(_ images: [[String: Any]], to body: Data?) throws -> Data? {
    guard let body, var object = try JSONSerialization.jsonObject(with: body) as? [String: Any],
      var messages = object["messages"] as? [[String: Any]], let first = messages.indices.first,
      let content = messages[first]["content"] as? [[String: Any]] else { return body }
    messages[first]["content"] = images + content
    object["messages"] = messages
    return try JSONSerialization.data(withJSONObject: object)
  }
}
