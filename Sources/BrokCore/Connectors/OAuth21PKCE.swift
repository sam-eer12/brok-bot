import CryptoKit
import Foundation
import Security

public struct ConnectorHTTPResponse: Sendable {
  public var statusCode: Int
  public var headers: [String: String]
  public var body: Data

  public init(statusCode: Int, headers: [String: String] = [:], body: Data) {
    self.statusCode = statusCode
    self.headers = headers
    self.body = body
  }
}

public protocol ConnectorHTTPClient: Sendable {
  func send(_ request: URLRequest) async throws -> ConnectorHTTPResponse
}

public struct URLSessionConnectorHTTPClient: ConnectorHTTPClient {
  private let session: URLSession

  public init(session: URLSession = .shared) {
    self.session = session
  }

  public func send(_ request: URLRequest) async throws -> ConnectorHTTPResponse {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    var headers: [String: String] = [:]
    for (k, v) in http.allHeaderFields {
      if let ks = k as? String, let vs = v as? String {
        headers[ks] = vs
      }
    }
    return ConnectorHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
  }
}

public struct PKCEPair: Equatable, Sendable {
  public var codeVerifier: String
  public var codeChallenge: String
  public let method: String = "S256"

  public init(codeVerifier: String, codeChallenge: String) {
    self.codeVerifier = codeVerifier
    self.codeChallenge = codeChallenge
  }

  public static func makeVerifier() -> String {
    var bytes = [UInt8](repeating: 0, count: 48)
    let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    if status != errSecSuccess {
      for i in bytes.indices {
        bytes[i] = UInt8.random(in: 0...255)
      }
    }
    return base64URL(Data(bytes))
  }

  public static func challenge(_ verifier: String) -> String {
    let digest = SHA256.hash(data: Data(verifier.utf8))
    return base64URL(Data(digest))
  }

  public static func generate() -> PKCEPair {
    fromVerifier(makeVerifier())
  }

  public static func fromVerifier(_ verifier: String) -> PKCEPair {
    PKCEPair(codeVerifier: verifier, codeChallenge: challenge(verifier))
  }

  public static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

public struct OAuthMetadata: Codable, Equatable, Sendable {
  public var authorizationEndpoint: URL
  public var tokenEndpoint: URL
  public var registrationEndpoint: URL?
  public var scopesSupported: [String]

  enum CodingKeys: String, CodingKey {
    case authorizationEndpoint = "authorization_endpoint"
    case tokenEndpoint = "token_endpoint"
    case registrationEndpoint = "registration_endpoint"
    case scopesSupported = "scopes_supported"
  }

  public init(
    authorizationEndpoint: URL,
    tokenEndpoint: URL,
    registrationEndpoint: URL? = nil,
    scopesSupported: [String] = []
  ) {
    self.authorizationEndpoint = authorizationEndpoint
    self.tokenEndpoint = tokenEndpoint
    self.registrationEndpoint = registrationEndpoint
    self.scopesSupported = scopesSupported
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    authorizationEndpoint = try c.decode(URL.self, forKey: .authorizationEndpoint)
    tokenEndpoint = try c.decode(URL.self, forKey: .tokenEndpoint)
    registrationEndpoint = try c.decodeIfPresent(URL.self, forKey: .registrationEndpoint)
    scopesSupported = try c.decodeIfPresent([String].self, forKey: .scopesSupported) ?? []
  }
}

public struct OAuthClientRegistration: Codable, Equatable, Sendable {
  public var clientID: String
  public var clientSecret: String?
  public var redirectURIs: [String]

  enum CodingKeys: String, CodingKey {
    case clientID = "client_id"
    case clientSecret = "client_secret"
    case redirectURIs = "redirect_uris"
  }

  public init(clientID: String, clientSecret: String? = nil, redirectURIs: [String]) {
    self.clientID = clientID
    self.clientSecret = clientSecret
    self.redirectURIs = redirectURIs
  }
}

public struct OAuthTokenSet: Codable, Equatable, Sendable {
  public var accessToken: String
  public var tokenType: String
  public var refreshToken: String?
  public var expiresAtMs: Int64?
  public var scope: String?

  public init(
    accessToken: String,
    tokenType: String = "Bearer",
    refreshToken: String? = nil,
    expiresAtMs: Int64? = nil,
    scope: String? = nil
  ) {
    self.accessToken = accessToken
    self.tokenType = tokenType
    self.refreshToken = refreshToken
    self.expiresAtMs = expiresAtMs
    self.scope = scope
  }

  public func isExpired(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> Bool {
    guard let expiresAtMs else { return false }
    return nowMs >= (expiresAtMs - 30_000)
  }
}

public enum OAuth21Error: Error, LocalizedError, Sendable {
  case discoveryFailed(Int)
  case registrationFailed(Int, String)
  case tokenExchangeFailed(Int, String)
  case invalidURL

  public var errorDescription: String? {
    switch self {
    case .discoveryFailed(let code): return "OAuth metadata discovery failed (HTTP \(code))."
    case .registrationFailed(let code, let msg): return "Dynamic client registration failed (HTTP \(code)): \(msg)"
    case .tokenExchangeFailed(let code, let msg): return "OAuth token request failed (HTTP \(code)): \(msg)"
    case .invalidURL: return "Invalid OAuth URL."
    }
  }
}

/// Pure-Swift OAuth 2.1 + Dynamic Client Registration + PKCE (`S256`) client storing tokens
/// exclusively inside `SecretStorePort` (`oauth:<connectorID>`).
public actor OAuth21PKCEClient {
  private let http: any ConnectorHTTPClient
  private let secretStore: any SecretStorePort

  public init(
    http: any ConnectorHTTPClient = URLSessionConnectorHTTPClient(),
    secretStore: any SecretStorePort
  ) {
    self.http = http
    self.secretStore = secretStore
  }

  /// RFC 8414 discovery: the well-known URL for an authorization server, path-aware.
  public static func metadataURL(from serverURL: URL) -> URL? {
    guard let host = serverURL.host, ["https", "http"].contains(serverURL.scheme?.lowercased() ?? "") else {
      return nil
    }
    var components = URLComponents()
    components.scheme = serverURL.scheme
    components.host = host
    components.port = serverURL.port
    components.path = "/.well-known/oauth-authorization-server" + serverURL.path
    return components.url
  }

  public func discoverMetadata(issuerBaseURL: URL) async throws -> OAuthMetadata {
    guard let wellKnown = Self.metadataURL(from: issuerBaseURL) else {
      throw OAuth21Error.invalidURL
    }
    var req = URLRequest(url: wellKnown)
    req.httpMethod = "GET"
    let resp = try await http.send(req)
    guard (200...299).contains(resp.statusCode) else {
      throw OAuth21Error.discoveryFailed(resp.statusCode)
    }
    return try JSONDecoder().decode(OAuthMetadata.self, from: resp.body)
  }

  public func registerClient(
    registrationEndpoint: URL,
    clientName: String = "Brok Bot",
    redirectURI: String
  ) async throws -> OAuthClientRegistration {
    var req = URLRequest(url: registrationEndpoint)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let payload: [String: Any] = [
      "client_name": clientName,
      "redirect_uris": [redirectURI],
      "grant_types": ["authorization_code", "refresh_token"],
      "response_types": ["code"],
      "token_endpoint_auth_method": "none",
    ]
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    let resp = try await http.send(req)
    guard (200...299).contains(resp.statusCode) else {
      throw OAuth21Error.registrationFailed(resp.statusCode, String(decoding: resp.body, as: UTF8.self))
    }
    return try JSONDecoder().decode(OAuthClientRegistration.self, from: resp.body)
  }

  public nonisolated func authorizationURL(
    metadata: OAuthMetadata,
    clientID: String,
    redirectURI: String,
    scopes: [String],
    state: String,
    pkce: PKCEPair
  ) throws -> URL {
    guard var comps = URLComponents(url: metadata.authorizationEndpoint, resolvingAgainstBaseURL: false) else {
      throw OAuth21Error.invalidURL
    }
    var items: [URLQueryItem] = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "code_challenge", value: pkce.codeChallenge),
      URLQueryItem(name: "code_challenge_method", value: pkce.method),
    ]
    if !scopes.isEmpty {
      items.append(URLQueryItem(name: "scope", value: scopes.joined(separator: " ")))
    }
    comps.queryItems = items
    guard let url = comps.url else { throw OAuth21Error.invalidURL }
    return url
  }

  @discardableResult
  public func exchangeCode(
    connectorID: String,
    tokenEndpoint: URL,
    clientID: String,
    redirectURI: String,
    code: String,
    codeVerifier: String,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) async throws -> OAuthTokenSet {
    let params = [
      ("grant_type", "authorization_code"),
      ("client_id", clientID),
      ("redirect_uri", redirectURI),
      ("code", code),
      ("code_verifier", codeVerifier),
    ]
    let tokens = try await postTokenForm(endpoint: tokenEndpoint, params: params, nowMs: nowMs)
    try await saveTokens(tokens, connectorID: connectorID)
    return tokens
  }

  @discardableResult
  public func refreshAccessToken(
    connectorID: String,
    tokenEndpoint: URL,
    clientID: String,
    refreshToken: String,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) async throws -> OAuthTokenSet {
    let params = [
      ("grant_type", "refresh_token"),
      ("client_id", clientID),
      ("refresh_token", refreshToken),
    ]
    let tokens = try await postTokenForm(endpoint: tokenEndpoint, params: params, nowMs: nowMs)
    try await saveTokens(tokens, connectorID: connectorID)
    return tokens
  }

  public func loadTokens(connectorID: String) async throws -> OAuthTokenSet? {
    guard let raw = try await secretStore.getSecret(forAccount: "oauth:\(connectorID)"),
          let data = raw.data(using: .utf8)
    else { return nil }
    return try JSONDecoder().decode(OAuthTokenSet.self, from: data)
  }

  private func saveTokens(_ tokens: OAuthTokenSet, connectorID: String) async throws {
    let encoded = try JSONEncoder().encode(tokens)
    try await secretStore.setSecret(String(decoding: encoded, as: UTF8.self), forAccount: "oauth:\(connectorID)")
  }

  private func postTokenForm(
    endpoint: URL,
    params: [(String, String)],
    nowMs: Int64
  ) async throws -> OAuthTokenSet {
    var req = URLRequest(url: endpoint)
    req.httpMethod = "POST"
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    var comps = URLComponents()
    comps.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
    req.httpBody = Data((comps.percentEncodedQuery ?? "").utf8)

    let resp = try await http.send(req)
    guard (200...299).contains(resp.statusCode) else {
      throw OAuth21Error.tokenExchangeFailed(resp.statusCode, String(decoding: resp.body, as: UTF8.self))
    }

    guard let raw = try JSONSerialization.jsonObject(with: resp.body) as? [String: Any],
          let accessToken = raw["access_token"] as? String
    else {
      throw OAuth21Error.tokenExchangeFailed(resp.statusCode, "Missing access_token in response.")
    }

    let expiresIn = (raw["expires_in"] as? NSNumber)?.int64Value
    let expiresAtMs = expiresIn.map { nowMs + $0 * 1000 }
    return OAuthTokenSet(
      accessToken: accessToken,
      tokenType: (raw["token_type"] as? String) ?? "Bearer",
      refreshToken: raw["refresh_token"] as? String,
      expiresAtMs: expiresAtMs,
      scope: raw["scope"] as? String
    )
  }
}
