import Foundation

public enum MCPClientError: Error, LocalizedError, Sendable {
  case httpError(Int, String)
  case invalidResponse(String)
  case rpcError(Int, String)

  public var errorDescription: String? {
    switch self {
    case .httpError(let code, let body): return "MCP server HTTP \(code): \(body)"
    case .invalidResponse(let msg): return "Invalid MCP response: \(msg)"
    case .rpcError(let code, let msg): return "MCP JSON-RPC error \(code): \(msg)"
    }
  }
}

public protocol MCPTransportPort: Sendable {
  func request(method: String, params: JSONValue) async throws -> JSONValue
}

/// Streamable HTTP / JSON-RPC transport for remote MCP servers with optional Bearer OAuth token.
public actor HTTPMCPTransport: MCPTransportPort {
  private let endpoint: URL
  private let http: any ConnectorHTTPClient
  private var bearerToken: String?
  private var sessionID: String?
  private var nextID: Int64 = 1

  public init(
    endpoint: URL,
    bearerToken: String? = nil,
    http: any ConnectorHTTPClient = URLSessionConnectorHTTPClient()
  ) {
    self.endpoint = endpoint
    self.bearerToken = bearerToken
    self.http = http
  }

  public func setBearerToken(_ token: String?) {
    self.bearerToken = token
  }

  public func request(method: String, params: JSONValue) async throws -> JSONValue {
    let reqID = nextID
    nextID += 1

    var urlReq = URLRequest(url: endpoint)
    urlReq.httpMethod = "POST"
    urlReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlReq.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
    if let bearerToken, !bearerToken.isEmpty {
      urlReq.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
    }
    if let sessionID {
      urlReq.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
    }

    let bodyObj: [String: Any] = [
      "jsonrpc": "2.0",
      "id": reqID,
      "method": method,
      "params": params.toFoundation(),
    ]
    urlReq.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

    let resp = try await http.send(urlReq)
    for (k, v) in resp.headers where k.lowercased() == "mcp-session-id" {
      sessionID = v
    }

    guard (200...299).contains(resp.statusCode) else {
      throw MCPClientError.httpError(resp.statusCode, String(decoding: resp.body, as: UTF8.self))
    }

    let rawText = String(decoding: resp.body, as: UTF8.self)
    let jsonPayloadData: Data
    if rawText.contains("data:") {
      // Extract last JSON data payload from SSE-wrapped response
      let lines = rawText.components(separatedBy: .newlines)
      let lastData = lines.last(where: { $0.hasPrefix("data:") })?
        .dropFirst(5)
        .trimmingCharacters(in: .whitespaces) ?? rawText
      jsonPayloadData = Data(lastData.utf8)
    } else {
      jsonPayloadData = resp.body
    }

    guard let raw = try JSONSerialization.jsonObject(with: jsonPayloadData) as? [String: Any],
          let mapped = JSONValue.fromFoundation(raw)?.objectValue
    else {
      throw MCPClientError.invalidResponse("Expected JSON-RPC response object")
    }

    if let err = mapped["error"]?.objectValue {
      let code = Int(err["code"]?.intValue ?? -1)
      let message = err["message"]?.stringValue ?? "Unknown MCP error"
      throw MCPClientError.rpcError(code, message)
    }
    return mapped["result"] ?? .object([:])
  }
}

/// Live Model Context Protocol (MCP) client connecting to HTTP or stdio servers and syncing
/// discovered tools directly into `ToolCatalog`.
public actor MCPClient {
  public let serverID: String
  private let transport: any MCPTransportPort

  public init(serverID: String, transport: any MCPTransportPort) {
    self.serverID = serverID
    self.transport = transport
  }

  public func initialize() async throws -> JSONValue {
    try await transport.request(method: "initialize", params: .object([
      "protocolVersion": .string("2024-11-05"),
      "capabilities": .object([:]),
      "clientInfo": .object(["name": .string("BrokBot"), "version": .string("0.1.0")]),
    ]))
  }

  public func listTools(defaultRisk: ToolActionRisk = .externalCommit) async throws -> [ToolDefinition] {
    let result = try await transport.request(method: "tools/list", params: .object([:]))
    let items = result.objectValue?["tools"]?.arrayValue ?? []
    return items.compactMap { item in
      guard let obj = item.objectValue,
            let name = obj["name"]?.stringValue,
            !name.isEmpty
      else { return nil }
      let description = obj["description"]?.stringValue ?? ""
      let schema = obj["inputSchema"] ?? .object(["type": .string("object"), "properties": .object([:])])
      let inferredRisk: ToolActionRisk = Self.inferRisk(name: name, fallback: defaultRisk)
      return ToolDefinition(
        name: name,
        serverID: serverID,
        description: description,
        inputSchema: schema,
        risk: inferredRisk
      )
    }
  }

  public func callTool(name: String, arguments: JSONValue) async throws -> UntrustedToolOutput {
    let result = try await transport.request(method: "tools/call", params: .object([
      "name": .string(name),
      "arguments": arguments,
    ]))

    let blocks = result.objectValue?["content"]?.arrayValue ?? []
    let texts = blocks.compactMap { block -> String? in
      block.objectValue?["text"]?.stringValue
    }
    let combined = texts.isEmpty
      ? ((try? result.canonicalJSONString()) ?? "{}")
      : texts.joined(separator: "\n")

    return UntrustedToolOutput(
      source: "mcp:\(serverID):\(name)",
      content: combined,
      isExternalUntrusted: true
    )
  }

  @discardableResult
  public func syncIntoCatalog(
    _ catalog: ToolCatalog,
    connectorName: String,
    serverGuide: String? = nil,
    defaultRisk: ToolActionRisk = .externalCommit
  ) async throws -> [ToolDefinition] {
    _ = try await initialize()
    let tools = try await listTools(defaultRisk: defaultRisk)
    await catalog.registerConnector(ConnectorDescriptor(
      id: serverID,
      name: connectorName,
      kind: .mcpOAuth21PKCE,
      isConnected: true,
      serverGuide: serverGuide
    ))
    await catalog.registerTools(tools)
    return tools
  }

  private static func inferRisk(name: String, fallback: ToolActionRisk) -> ToolActionRisk {
    let lower = name.lowercased()
    if lower.contains("get_") || lower.contains("list_") || lower.contains("read_")
        || lower.contains("search_") || lower.contains("find_") || lower.contains("fetch_")
    {
      return .readOnly
    }
    if lower.contains("pay") || lower.contains("delete_") || lower.contains("remove_") {
      return .paymentOrDestructiveHost
    }
    return fallback
  }
}
