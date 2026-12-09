import Foundation

public enum ComposioError: Error, LocalizedError, Sendable {
  case missingAPIKey
  case httpError(Int, String)
  case invalidResponse

  public var errorDescription: String? {
    switch self {
    case .missingAPIKey: return "No BYO Composio API key configured in Keychain."
    case .httpError(let code, let body): return "Composio API HTTP \(code): \(body)"
    case .invalidResponse: return "Invalid Composio API response."
    }
  }
}

/// Direct BYO Composio REST v3 client (`https://backend.composio.dev/api/v3`) using the owner's
/// own Keychain API key (`composio:api_key`) with zero intermediary proxy servers.
public actor ComposioClient {
  public static let defaultBaseURL = URL(string: "https://backend.composio.dev/api/v3")!
  public static let secretAccountKey = "composio:api_key"

  private let baseURL: URL
  private let http: any ConnectorHTTPClient
  private let secretStore: any SecretStorePort

  public init(
    baseURL: URL = defaultBaseURL,
    http: any ConnectorHTTPClient = URLSessionConnectorHTTPClient(),
    secretStore: any SecretStorePort
  ) {
    self.baseURL = baseURL
    self.http = http
    self.secretStore = secretStore
  }

  public func listTools(toolkits: [String] = [], limit: Int = 50) async throws -> [ToolDefinition] {
    let apiKey = try await requireAPIKey()
    var comps = URLComponents(
      url: baseURL.appendingPathComponent("tools"),
      resolvingAgainstBaseURL: false
    )!
    var queryItems = [URLQueryItem(name: "limit", value: String(max(1, limit)))]
    if !toolkits.isEmpty {
      queryItems.append(URLQueryItem(name: "toolkit_slug", value: toolkits.joined(separator: ",")))
    }
    comps.queryItems = queryItems

    var req = URLRequest(url: comps.url!)
    req.httpMethod = "GET"
    req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
    req.setValue("application/json", forHTTPHeaderField: "Accept")

    let resp = try await http.send(req)
    guard (200...299).contains(resp.statusCode) else {
      throw ComposioError.httpError(resp.statusCode, String(decoding: resp.body, as: UTF8.self))
    }

    guard let raw = try JSONSerialization.jsonObject(with: resp.body) as? [String: Any] else {
      throw ComposioError.invalidResponse
    }
    let items = (raw["items"] as? [[String: Any]]) ?? (raw["data"] as? [[String: Any]]) ?? []
    return items.compactMap { item in
      guard let slug = (item["slug"] as? String) ?? (item["name"] as? String), !slug.isEmpty else {
        return nil
      }
      let desc = (item["description"] as? String) ?? ""
      let toolkit = ((item["toolkit"] as? [String: Any])?["slug"] as? String) ?? "composio"
      let params = (item["input_parameters"].flatMap { JSONValue.fromFoundation($0) })
        ?? .object(["type": .string("object"), "properties": .object([:])])
      let lower = slug.lowercased()
      let risk: ToolActionRisk = (lower.contains("get") || lower.contains("list") || lower.contains("search"))
        ? .readOnly
        : .externalCommit

      return ToolDefinition(
        name: slug,
        serverID: "composio:\(toolkit)",
        description: desc,
        inputSchema: params,
        risk: risk
      )
    }
  }

  public func executeAction(
    toolSlug: String,
    connectedAccountID: String? = nil,
    arguments: JSONValue
  ) async throws -> UntrustedToolOutput {
    let apiKey = try await requireAPIKey()
    let endpoint = baseURL
      .appendingPathComponent("tools/execute")
      .appendingPathComponent(toolSlug)

    var req = URLRequest(url: endpoint)
    req.httpMethod = "POST"
    req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")

    var payload: [String: Any] = ["arguments": arguments.toFoundation()]
    if let connectedAccountID, !connectedAccountID.isEmpty {
      payload["connected_account_id"] = connectedAccountID
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)

    let resp = try await http.send(req)
    guard (200...299).contains(resp.statusCode) else {
      throw ComposioError.httpError(resp.statusCode, String(decoding: resp.body, as: UTF8.self))
    }

    return UntrustedToolOutput(
      source: "composio:\(toolSlug)",
      content: String(decoding: resp.body, as: UTF8.self),
      mimeType: "application/json",
      isExternalUntrusted: true
    )
  }

  @discardableResult
  public func syncIntoCatalog(_ catalog: ToolCatalog, toolkits: [String] = []) async throws -> [ToolDefinition] {
    let tools = try await listTools(toolkits: toolkits)
    await catalog.registerConnector(ConnectorDescriptor(
      id: "composio",
      name: "Composio (BYO)",
      kind: .composioBYO,
      isConnected: true,
      serverGuide: "BYO Composio toolkit actions. Always verify arguments before external writes."
    ))
    await catalog.registerTools(tools)
    return tools
  }

  private func requireAPIKey() async throws -> String {
    guard let key = try await secretStore.getSecret(forAccount: Self.secretAccountKey),
          !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw ComposioError.missingAPIKey
    }
    return key
  }
}
