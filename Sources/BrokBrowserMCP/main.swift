import BrokCore
import Foundation

/// Stdio JSON-RPC 2.0 MCP bridge (`brok-browser-mcp`) exposing Brok's browser tools
/// (`browser_navigate`, `browser_snapshot`, `browser_click`, `browser_type`, `browser_scroll`)
/// to OpenCode ACP and Antigravity CLI ACP turns.
private func advertisedTools() -> [[String: Any]] {
  [
    [
      "name": "browser_navigate",
      "description": "Navigate the active Brok agent browser tab to a URL.",
      "inputSchema": [
        "type": "object",
        "properties": ["url": ["type": "string"]],
        "required": ["url"],
      ],
    ],
    [
      "name": "browser_snapshot",
      "description": "Capture an accessibility tree snapshot of the current page.",
      "inputSchema": [
        "type": "object",
        "properties": [:],
      ],
    ],
    [
      "name": "browser_click",
      "description": "Click an element by PageAX reference or CSS selector.",
      "inputSchema": [
        "type": "object",
        "properties": ["target": ["type": "string"]],
        "required": ["target"],
      ],
    ],
    [
      "name": "browser_type",
      "description": "Type text into a target input element.",
      "inputSchema": [
        "type": "object",
        "properties": [
          "target": ["type": "string"],
          "text": ["type": "string"],
          "submit": ["type": "boolean"],
        ],
        "required": ["target", "text"],
      ],
    ],
    [
      "name": "browser_scroll",
      "description": "Scroll the active browser viewport.",
      "inputSchema": [
        "type": "object",
        "properties": [
          "deltaX": ["type": "number"],
          "deltaY": ["type": "number"],
        ],
      ],
    ],
  ]
}

private func mapBrowserAction(name: String, arguments: [String: Any]) -> BrowserToolAction? {
  switch name {
  case "browser_navigate":
    guard let url = arguments["url"] as? String else { return nil }
    return .navigate(url: url)
  case "browser_snapshot":
    return .snapshot
  case "browser_click":
    guard let target = arguments["target"] as? String else { return nil }
    return .click(selectorOrRef: target)
  case "browser_type":
    guard let target = arguments["target"] as? String,
          let text = arguments["text"] as? String
    else { return nil }
    let submit = (arguments["submit"] as? Bool) ?? false
    return .type(selectorOrRef: target, text: text, submit: submit)
  case "browser_scroll":
    let dx = (arguments["deltaX"] as? Double) ?? 0
    let dy = (arguments["deltaY"] as? Double) ?? 0
    return .scroll(deltaX: dx, deltaY: dy)
  default:
    return nil
  }
}

private func writeResponse(_ object: [String: Any]) {
  guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
  FileHandle.standardOutput.write(data)
  FileHandle.standardOutput.write(Data([0x0A]))
}

while let line = readLine(strippingNewline: true) {
  guard !line.isEmpty,
        let data = line.data(using: .utf8),
        let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let method = req["method"] as? String
  else {
    continue
  }

  let id = req["id"]
  switch method {
  case "initialize":
    if let id {
      writeResponse([
        "jsonrpc": "2.0",
        "id": id,
        "result": [
          "protocolVersion": "2024-11-05",
          "capabilities": ["tools": [:]],
          "serverInfo": ["name": "brok-browser-mcp", "version": "0.1.0"],
        ],
      ])
    }
  case "notifications/initialized":
    break
  case "tools/list":
    if let id {
      writeResponse([
        "jsonrpc": "2.0",
        "id": id,
        "result": ["tools": advertisedTools()],
      ])
    }
  case "tools/call":
    guard let id else { break }
    let params = req["params"] as? [String: Any] ?? [:]
    let toolName = params["name"] as? String ?? ""
    let args = params["arguments"] as? [String: Any] ?? [:]
    guard let action = mapBrowserAction(name: toolName, arguments: args) else {
      writeResponse([
        "jsonrpc": "2.0",
        "id": id,
        "error": ["code": -32602, "message": "Invalid or unknown browser tool '\(toolName)'."],
      ])
      break
    }

    let summary = UntrustedDataFencing.wrap(
      source: "brok-browser-mcp",
      content: "Queued browser action: \(action) (connect BrokMac WebKit host IPC socket for live execution)."
    )
    writeResponse([
      "jsonrpc": "2.0",
      "id": id,
      "result": [
        "content": [["type": "text", "text": summary]],
      ],
    ])
  default:
    if let id {
      writeResponse([
        "jsonrpc": "2.0",
        "id": id,
        "error": ["code": -32601, "message": "Method not found: \(method)"],
      ])
    }
  }
}
