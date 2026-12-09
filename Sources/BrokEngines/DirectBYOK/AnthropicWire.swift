import BrokCore
import Foundation

/// Native Swift wire client for Anthropic Messages API (`/v1/messages`).
/// Supports streaming SSE (`text_delta`, `thinking_delta`, `signature_delta`, `input_json_delta`),
/// extended thinking block preservation across multi-round tool calls, and ephemeral prompt caching.
public enum AnthropicWire {
  public static let apiVersion = "2023-06-01"

  public static func thinkingBudgetTokens(for effort: ModelEffort) -> Int? {
    switch effort {
    case .off: return nil
    case .minimal: return 1024
    case .low: return 2048
    case .medium: return 6144
    case .high: return 16_384
    case .xhigh, .max: return 32_768
    }
  }

  public static func buildRequest(
    baseURL: String,
    apiKey: String,
    model: String,
    effort: ModelEffort,
    systemPrompt: String,
    messages: [WireMessage],
    tools: [ToolDefinition],
    maxTokens: Int = 8192,
    timeoutSeconds: TimeInterval = 120
  ) throws -> URLRequest {
    let trimmedBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
    let endpoint = trimmedBase.hasSuffix("/v1/messages") ? trimmedBase : trimmedBase + "/v1/messages"
    guard let url = URL(string: endpoint) else {
      throw URLError(.badURL)
    }

    var req = URLRequest(url: url, timeoutInterval: timeoutSeconds)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
    req.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")

    let budget = thinkingBudgetTokens(for: effort)
    let resolvedMaxTokens = budget.map { max(maxTokens, $0 + 2048) } ?? maxTokens

    var body: [String: Any] = [
      "model": model,
      "stream": true,
      "max_tokens": resolvedMaxTokens,
      "messages": encodeMessages(messages),
    ]

    if !systemPrompt.isEmpty {
      body["system"] = [
        [
          "type": "text",
          "text": systemPrompt,
          "cache_control": ["type": "ephemeral"],
        ] as [String: Any]
      ]
    }

    if let budget {
      body["thinking"] = [
        "type": "enabled",
        "budget_tokens": budget,
      ] as [String: Any]
    }

    if !tools.isEmpty {
      var encodedTools: [[String: Any]] = tools.map { tool in
        [
          "name": tool.name,
          "description": tool.description,
          "input_schema": tool.inputSchema.toFoundation(),
        ]
      }
      // Ephemeral cache breakpoint on the last tool definition
      if var last = encodedTools.popLast() {
        last["cache_control"] = ["type": "ephemeral"]
        encodedTools.append(last)
      }
      body["tools"] = encodedTools
    }

    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    return req
  }

  private static func encodeMessages(_ messages: [WireMessage]) -> [[String: Any]] {
    var out: [[String: Any]] = []
    var pendingToolResults: [[String: Any]] = []

    func flushToolResults() {
      guard !pendingToolResults.isEmpty else { return }
      out.append(["role": "user", "content": pendingToolResults])
      pendingToolResults.removeAll(keepingCapacity: true)
    }

    for msg in messages {
      switch msg.role {
      case .tool:
        let text = msg.blocks.compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined(separator: "\n")
        pendingToolResults.append([
          "type": "tool_result",
          "tool_use_id": msg.toolCallID ?? "",
          "content": text,
        ])
      case .user:
        flushToolResults()
        let contentBlocks: [[String: Any]] = msg.blocks.compactMap { block in
          if case .text(let s) = block {
            return ["type": "text", "text": s]
          }
          return nil
        }
        out.append(["role": "user", "content": contentBlocks])
      case .assistant:
        flushToolResults()
        let contentBlocks: [[String: Any]] = msg.blocks.compactMap { block in
          switch block {
          case .thinking(let text, let signature):
            var dict: [String: Any] = ["type": "thinking", "thinking": text]
            if let signature, !signature.isEmpty {
              dict["signature"] = signature
            }
            return dict
          case .text(let s):
            return ["type": "text", "text": s]
          case .toolUse(let id, let name, let input):
            return [
              "type": "tool_use",
              "id": id,
              "name": name,
              "input": input.toFoundation(),
            ]
          }
        }
        if !contentBlocks.isEmpty {
          out.append(["role": "assistant", "content": contentBlocks])
        }
      }
    }
    flushToolResults()
    return out
  }

  public struct StreamAccumulator: Sendable {
    private enum BlockState {
      case text
      case thinking
      case toolUse(id: String, name: String, json: String)
    }

    private var activeBlocks: [Int: BlockState] = [:]
    private var inputTokens = 0
    private var outputTokens = 0
    private var cacheReadTokens = 0
    private var cacheWriteTokens = 0
    private var stopReason = "end_turn"
    private var finished = false

    public init() {}

    public mutating func consume(_ sse: SSEEvent) -> [WireStreamEvent] {
      guard let data = sse.data.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else {
        return []
      }

      let eventType = sse.event ?? (json["type"] as? String) ?? ""
      var events: [WireStreamEvent] = []

      switch eventType {
      case "message_start":
        if let message = json["message"] as? [String: Any],
           let usage = message["usage"] as? [String: Any]
        {
          inputTokens += (usage["input_tokens"] as? Int) ?? 0
          cacheReadTokens += (usage["cache_read_input_tokens"] as? Int) ?? 0
          cacheWriteTokens += (usage["cache_creation_input_tokens"] as? Int) ?? 0
          outputTokens += (usage["output_tokens"] as? Int) ?? 0
        }

      case "content_block_start":
        if let index = json["index"] as? Int,
           let block = json["content_block"] as? [String: Any],
           let blockType = block["type"] as? String
        {
          switch blockType {
          case "text":
            activeBlocks[index] = .text
            if let initial = block["text"] as? String, !initial.isEmpty {
              events.append(.textDelta(initial))
            }
          case "thinking":
            activeBlocks[index] = .thinking
            if let initial = block["thinking"] as? String, !initial.isEmpty {
              events.append(.thinkingDelta(initial))
            }
          case "tool_use":
            let id = (block["id"] as? String) ?? "tool_\(index)"
            let name = (block["name"] as? String) ?? ""
            activeBlocks[index] = .toolUse(id: id, name: name, json: "")
          default:
            break
          }
        }

      case "content_block_delta":
        if let index = json["index"] as? Int,
           let delta = json["delta"] as? [String: Any],
           let deltaType = delta["type"] as? String
        {
          switch deltaType {
          case "text_delta":
            if let text = delta["text"] as? String, !text.isEmpty {
              events.append(.textDelta(text))
            }
          case "thinking_delta":
            if let thinking = delta["thinking"] as? String, !thinking.isEmpty {
              events.append(.thinkingDelta(thinking))
            }
          case "signature_delta":
            if let signature = delta["signature"] as? String, !signature.isEmpty {
              events.append(.signatureDelta(signature))
            }
          case "input_json_delta":
            if let partial = delta["partial_json"] as? String,
               case .toolUse(let id, let name, let existing) = activeBlocks[index]
            {
              activeBlocks[index] = .toolUse(id: id, name: name, json: existing + partial)
            }
          default:
            break
          }
        }

      case "content_block_stop":
        if let index = json["index"] as? Int,
           case .toolUse(let id, let name, let rawJSON) = activeBlocks.removeValue(forKey: index)
        {
          let args = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : rawJSON
          events.append(.toolCallCompleted(WireToolCall(id: id, name: name, argumentsJSON: args)))
        } else if let index = json["index"] as? Int {
          activeBlocks.removeValue(forKey: index)
        }

      case "message_delta":
        if let delta = json["delta"] as? [String: Any],
           let reason = delta["stop_reason"] as? String
        {
          stopReason = reason
        }
        if let usage = json["usage"] as? [String: Any] {
          if let out = usage["output_tokens"] as? Int {
            outputTokens = max(outputTokens, out)
          }
          if let inp = usage["input_tokens"] as? Int, inp > 0 {
            inputTokens = inp
          }
          if let cr = usage["cache_read_input_tokens"] as? Int, cr > 0 {
            cacheReadTokens = cr
          }
          if let cw = usage["cache_creation_input_tokens"] as? Int, cw > 0 {
            cacheWriteTokens = cw
          }
        }

      case "message_stop":
        if !finished {
          finished = true
          events.append(.usage(WireUsage(
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedTokens: cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens
          )))
          events.append(.done(stopReason: stopReason))
        }

      default:
        break
      }

      return events
    }

    public mutating func finish() -> [WireStreamEvent] {
      guard !finished else { return [] }
      finished = true
      var events: [WireStreamEvent] = []
      for index in activeBlocks.keys.sorted() {
        if case .toolUse(let id, let name, let rawJSON) = activeBlocks.removeValue(forKey: index) {
          let args = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : rawJSON
          events.append(.toolCallCompleted(WireToolCall(id: id, name: name, argumentsJSON: args)))
        }
      }
      events.append(.usage(WireUsage(
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        cachedTokens: cacheReadTokens,
        cacheWriteTokens: cacheWriteTokens
      )))
      events.append(.done(stopReason: stopReason))
      return events
    }
  }
}
