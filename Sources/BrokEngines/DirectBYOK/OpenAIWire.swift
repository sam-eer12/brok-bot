import BrokCore
import Foundation

public struct WireToolCall: Codable, Equatable, Sendable {
  public var id: String
  public var name: String
  public var argumentsJSON: String

  public init(id: String, name: String, argumentsJSON: String) {
    self.id = id
    self.name = name
    self.argumentsJSON = argumentsJSON
  }

  public func parsedArguments() -> JSONValue {
    guard let data = argumentsJSON.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data),
          let value = JSONValue.fromFoundation(obj)
    else {
      return .object([:])
    }
    return value
  }
}

public struct WireUsage: Codable, Equatable, Sendable {
  public var inputTokens: Int
  public var outputTokens: Int
  public var cachedTokens: Int
  public var cacheWriteTokens: Int

  public init(
    inputTokens: Int = 0,
    outputTokens: Int = 0,
    cachedTokens: Int = 0,
    cacheWriteTokens: Int = 0
  ) {
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.cachedTokens = cachedTokens
    self.cacheWriteTokens = cacheWriteTokens
  }
}

public enum WireStreamEvent: Equatable, Sendable {
  case textDelta(String)
  case thinkingDelta(String)
  case signatureDelta(String)
  case toolCallCompleted(WireToolCall)
  case usage(WireUsage)
  case done(stopReason: String)
}

public enum WireContentBlock: Equatable, Sendable {
  case text(String)
  case thinking(text: String, signature: String?)
  case toolUse(id: String, name: String, input: JSONValue)
}

public struct WireMessage: Equatable, Sendable {
  public enum Role: String, Sendable {
    case user
    case assistant
    case tool
  }

  public var role: Role
  public var blocks: [WireContentBlock]
  public var toolCallID: String?
  public var toolName: String?

  public init(
    role: Role,
    blocks: [WireContentBlock],
    toolCallID: String? = nil,
    toolName: String? = nil
  ) {
    self.role = role
    self.blocks = blocks
    self.toolCallID = toolCallID
    self.toolName = toolName
  }

  public static func user(_ text: String) -> WireMessage {
    WireMessage(role: .user, blocks: [.text(text)])
  }

  public static func toolResult(callID: String, toolName: String, content: String) -> WireMessage {
    WireMessage(role: .tool, blocks: [.text(content)], toolCallID: callID, toolName: toolName)
  }
}

/// Builds OpenAI Chat Completions (`/chat/completions`) and Responses (`/responses`) requests
/// and parses streaming SSE deltas.
public enum OpenAIWire {
  public static func buildRequest(
    wire: ProviderWire,
    baseURL: String,
    apiKey: String?,
    model: String,
    effort: ModelEffort,
    systemPrompt: String,
    messages: [WireMessage],
    tools: [ToolDefinition],
    timeoutSeconds: TimeInterval = 120
  ) throws -> URLRequest {
    let trimmedBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
    let endpointPath = wire == .openaiResponses ? "/responses" : "/chat/completions"
    guard let url = URL(string: trimmedBase + endpointPath) else {
      throw URLError(.badURL)
    }

    var req = URLRequest(url: url, timeoutInterval: timeoutSeconds)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    if let apiKey, !apiKey.isEmpty {
      req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    }

    var body: [String: Any]
    if wire == .openaiResponses {
      body = buildResponsesBody(
        model: model,
        effort: effort,
        systemPrompt: systemPrompt,
        messages: messages,
        tools: tools
      )
    } else {
      body = buildChatCompletionsBody(
        model: model,
        effort: effort,
        systemPrompt: systemPrompt,
        messages: messages,
        tools: tools
      )
    }

    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    return req
  }

  private static func buildChatCompletionsBody(
    model: String,
    effort: ModelEffort,
    systemPrompt: String,
    messages: [WireMessage],
    tools: [ToolDefinition]
  ) -> [String: Any] {
    var payloadMessages: [[String: Any]] = []
    if !systemPrompt.isEmpty {
      payloadMessages.append(["role": "system", "content": systemPrompt])
    }

    for msg in messages {
      switch msg.role {
      case .user:
        let text = msg.blocks.compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined(separator: "\n")
        payloadMessages.append(["role": "user", "content": text])
      case .assistant:
        let text = msg.blocks.compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined()
        let toolUses: [[String: Any]] = msg.blocks.compactMap { block in
          guard case .toolUse(let id, let name, let input) = block else { return nil }
          let args = (try? input.canonicalJSONString()) ?? "{}"
          return [
            "id": id,
            "type": "function",
            "function": ["name": name, "arguments": args],
          ]
        }
        var entry: [String: Any] = ["role": "assistant"]
        entry["content"] = text.isEmpty && !toolUses.isEmpty ? NSNull() : text
        if !toolUses.isEmpty {
          entry["tool_calls"] = toolUses
        }
        payloadMessages.append(entry)
      case .tool:
        let text = msg.blocks.compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined(separator: "\n")
        payloadMessages.append([
          "role": "tool",
          "tool_call_id": msg.toolCallID ?? "",
          "content": text,
        ])
      }
    }

    var body: [String: Any] = [
      "model": model,
      "stream": true,
      "stream_options": ["include_usage": true],
      "messages": payloadMessages,
    ]
    if let reasoningEffort = mapReasoningEffort(effort) {
      body["reasoning_effort"] = reasoningEffort
    }
    if !tools.isEmpty {
      body["tools"] = tools.map { tool in
        [
          "type": "function",
          "function": [
            "name": tool.name,
            "description": tool.description,
            "parameters": tool.inputSchema.toFoundation(),
          ],
        ] as [String: Any]
      }
    }
    return body
  }

  private static func buildResponsesBody(
    model: String,
    effort: ModelEffort,
    systemPrompt: String,
    messages: [WireMessage],
    tools: [ToolDefinition]
  ) -> [String: Any] {
    var inputItems: [[String: Any]] = []
    for msg in messages {
      switch msg.role {
      case .user:
        let text = msg.blocks.compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined(separator: "\n")
        inputItems.append(["role": "user", "content": text])
      case .assistant:
        let text = msg.blocks.compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined()
        if !text.isEmpty {
          inputItems.append(["role": "assistant", "content": text])
        }
        for block in msg.blocks {
          if case .toolUse(let id, let name, let input) = block {
            let args = (try? input.canonicalJSONString()) ?? "{}"
            inputItems.append([
              "type": "function_call",
              "call_id": id,
              "name": name,
              "arguments": args,
            ])
          }
        }
      case .tool:
        let text = msg.blocks.compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined(separator: "\n")
        inputItems.append([
          "type": "function_call_output",
          "call_id": msg.toolCallID ?? "",
          "output": text,
        ])
      }
    }

    var body: [String: Any] = [
      "model": model,
      "stream": true,
      "input": inputItems,
    ]
    if !systemPrompt.isEmpty {
      body["instructions"] = systemPrompt
    }
    if let reasoningEffort = mapReasoningEffort(effort) {
      body["reasoning"] = ["effort": reasoningEffort]
    }
    if !tools.isEmpty {
      body["tools"] = tools.map { tool in
        [
          "type": "function",
          "name": tool.name,
          "description": tool.description,
          "parameters": tool.inputSchema.toFoundation(),
        ] as [String: Any]
      }
    }
    return body
  }

  /// The reasoning words in one Chat Completions `delta`. Hosts use `reasoning_content` (DeepSeek,
  /// Moonshot, vLLM) or `reasoning` (OpenRouter); OpenRouter may instead stream only
  /// `reasoning_details` pieces, whose `text` or `summary` is the words. Nil when there are none.
  /// Brok Native's direct session (BrokHarness) reads reasoning through this too.
  public static func reasoningText(inDelta delta: [String: Any]) -> String? {
    let direct = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
    if let direct, !direct.isEmpty { return direct }
    let pieces = (delta["reasoning_details"] as? [[String: Any]] ?? []).compactMap { piece -> String? in
      guard let chunk = (piece["text"] as? String) ?? (piece["summary"] as? String), !chunk.isEmpty else { return nil }
      return chunk
    }
    return pieces.isEmpty ? nil : pieces.joined()
  }

  /// The reasoning words in one completed Responses `reasoning` output item: its summary parts,
  /// then its content parts, each trimmed and separated by a blank line. Nil when there are none.
  public static func reasoningText(inResponsesItem item: [String: Any]) -> String? {
    guard item["type"] as? String == "reasoning" else { return nil }
    let summaries = (item["summary"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    let contents = (item["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    let combined = (summaries + contents)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: "\n\n")
    return combined.isEmpty ? nil : combined
  }

  public static func mapReasoningEffort(_ effort: ModelEffort) -> String? {
    switch effort {
    case .off: return nil
    case .minimal: return "low"
    case .low: return "low"
    case .medium: return "medium"
    case .high, .xhigh, .max: return "high"
    }
  }

  /// Stateful incremental SSE parser for both OpenAI Chat Completions and Responses APIs.
  public struct StreamAccumulator: Sendable {
    private var chatToolCalls: [Int: (id: String, name: String, args: String)] = [:]
    private var responsesToolCalls: [String: (id: String, name: String, args: String)] = [:]
    private var finished = false

    public init() {}

    public mutating func consume(_ sse: SSEEvent) -> [WireStreamEvent] {
      let data = sse.data.trimmingCharacters(in: .whitespacesAndNewlines)
      if data == "[DONE]" {
        var out: [WireStreamEvent] = flushToolCalls()
        if !finished {
          finished = true
          out.append(.done(stopReason: "stop"))
        }
        return out
      }

      guard let rawData = data.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any]
      else {
        return []
      }

      // Responses API event discrimination
      if let eventType = sse.event ?? (json["type"] as? String),
         eventType.hasPrefix("response.")
      {
        return consumeResponsesEvent(type: eventType, json: json)
      }

      return consumeChatCompletionsChunk(json)
    }

    public mutating func finish() -> [WireStreamEvent] {
      var out = flushToolCalls()
      if !finished {
        finished = true
        out.append(.done(stopReason: "stop"))
      }
      return out
    }

    private mutating func consumeChatCompletionsChunk(_ json: [String: Any]) -> [WireStreamEvent] {
      var events: [WireStreamEvent] = []

      if let usage = json["usage"] as? [String: Any] {
        let input = (usage["prompt_tokens"] as? Int) ?? 0
        let output = (usage["completion_tokens"] as? Int) ?? 0
        let details = usage["prompt_tokens_details"] as? [String: Any]
        let cached = (details?["cached_tokens"] as? Int) ?? 0
        events.append(.usage(WireUsage(inputTokens: input, outputTokens: output, cachedTokens: cached)))
      }

      guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else {
        return events
      }

      if let delta = first["delta"] as? [String: Any] {
        if let reasoning = OpenAIWire.reasoningText(inDelta: delta) {
          events.append(.thinkingDelta(reasoning))
        }
        if let content = delta["content"] as? String, !content.isEmpty {
          events.append(.textDelta(content))
        }
        if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
          for tc in toolCalls {
            let idx = (tc["index"] as? Int) ?? 0
            var existing = chatToolCalls[idx] ?? (id: "", name: "", args: "")
            if let id = tc["id"] as? String, !id.isEmpty {
              existing.id = id
            }
            if let fn = tc["function"] as? [String: Any] {
              if let name = fn["name"] as? String, !name.isEmpty {
                existing.name += name
              }
              if let args = fn["arguments"] as? String, !args.isEmpty {
                existing.args += args
              }
            }
            chatToolCalls[idx] = existing
          }
        }
      }

      if let finishReason = first["finish_reason"] as? String, !finishReason.isEmpty {
        events.append(contentsOf: flushToolCalls())
        finished = true
        events.append(.done(stopReason: finishReason))
      }

      return events
    }

    private mutating func consumeResponsesEvent(type: String, json: [String: Any]) -> [WireStreamEvent] {
      var events: [WireStreamEvent] = []
      switch type {
      case "response.output_text.delta":
        if let delta = json["delta"] as? String, !delta.isEmpty {
          events.append(.textDelta(delta))
        }
      case "response.reasoning_summary_text.delta", "response.reasoning.delta":
        if let delta = json["delta"] as? String, !delta.isEmpty {
          events.append(.thinkingDelta(delta))
        }
      case "response.output_item.added":
        if let item = json["item"] as? [String: Any],
           (item["type"] as? String) == "function_call",
           let itemID = item["id"] as? String
        {
          let callID = (item["call_id"] as? String) ?? itemID
          let name = (item["name"] as? String) ?? ""
          let args = (item["arguments"] as? String) ?? ""
          responsesToolCalls[itemID] = (id: callID, name: name, args: args)
        }
      case "response.function_call_arguments.delta":
        if let itemID = json["item_id"] as? String,
           let delta = json["delta"] as? String
        {
          var existing = responsesToolCalls[itemID] ?? (id: itemID, name: "", args: "")
          existing.args += delta
          responsesToolCalls[itemID] = existing
        }
      case "response.function_call_arguments.done":
        if let itemID = json["item_id"] as? String,
           let call = responsesToolCalls.removeValue(forKey: itemID)
        {
          let finalArgs = (json["arguments"] as? String) ?? call.args
          events.append(.toolCallCompleted(WireToolCall(id: call.id, name: call.name, argumentsJSON: finalArgs)))
        }
      case "response.completed":
        if let response = json["response"] as? [String: Any],
           let usage = response["usage"] as? [String: Any]
        {
          let input = (usage["input_tokens"] as? Int) ?? 0
          let output = (usage["output_tokens"] as? Int) ?? 0
          let details = usage["input_tokens_details"] as? [String: Any]
          let cached = (details?["cached_tokens"] as? Int) ?? 0
          events.append(.usage(WireUsage(inputTokens: input, outputTokens: output, cachedTokens: cached)))
        }
        events.append(contentsOf: flushToolCalls())
        finished = true
        events.append(.done(stopReason: "completed"))
      default:
        break
      }
      return events
    }

    private mutating func flushToolCalls() -> [WireStreamEvent] {
      var out: [WireStreamEvent] = []
      for idx in chatToolCalls.keys.sorted() {
        if let call = chatToolCalls.removeValue(forKey: idx), !call.name.isEmpty {
          out.append(.toolCallCompleted(WireToolCall(
            id: call.id.isEmpty ? "call_\(idx)" : call.id,
            name: call.name,
            argumentsJSON: call.args.isEmpty ? "{}" : call.args
          )))
        }
      }
      for key in responsesToolCalls.keys.sorted() {
        if let call = responsesToolCalls.removeValue(forKey: key), !call.name.isEmpty {
          out.append(.toolCallCompleted(WireToolCall(
            id: call.id,
            name: call.name,
            argumentsJSON: call.args.isEmpty ? "{}" : call.args
          )))
        }
      }
      return out
    }
  }
}
