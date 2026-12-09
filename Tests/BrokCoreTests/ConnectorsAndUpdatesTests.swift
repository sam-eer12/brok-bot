import Foundation
import Testing
@testable import BrokCore

private actor MockConnectorHTTP: ConnectorHTTPClient {
  private var scripted: [ConnectorHTTPResponse]
  private(set) var requests: [URLRequest] = []

  init(responses: [ConnectorHTTPResponse]) {
    self.scripted = responses
  }

  func send(_ request: URLRequest) async throws -> ConnectorHTTPResponse {
    requests.append(request)
    guard !scripted.isEmpty else {
      return ConnectorHTTPResponse(statusCode: 500, body: Data())
    }
    return scripted.removeFirst()
  }
}

@Suite("OAuth 2.1 PKCE, Live MCP, Composio, BrowserIPC, Updates & Theme Contrast")
struct ConnectorsAndUpdatesTests {
  @Test("OAuth 2.1 PKCE S256 challenge, auth URL, token exchange, and vault persistence")
  func oauth21PKCEFlow() async throws {
    // RFC 7636 Appendix B known vector
    let pkce = PKCEPair.fromVerifier("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
    #expect(pkce.codeChallenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")

    let tokenJSON = """
    {
      "access_token": "tok-access-123",
      "token_type": "Bearer",
      "refresh_token": "tok-refresh-456",
      "expires_in": 3600,
      "scope": "read write"
    }
    """
    let http = MockConnectorHTTP(responses: [
      ConnectorHTTPResponse(statusCode: 200, body: Data(tokenJSON.utf8)),
    ])
    let vault = InMemorySecretVault()
    let client = OAuth21PKCEClient(http: http, secretStore: vault)

    let meta = OAuthMetadata(
      authorizationEndpoint: URL(string: "https://auth.example.com/authorize")!,
      tokenEndpoint: URL(string: "https://auth.example.com/token")!
    )
    let authURL = try client.authorizationURL(
      metadata: meta,
      clientID: "client-abc",
      redirectURI: "brok://oauth/callback",
      scopes: ["read", "write"],
      state: "state-1",
      pkce: pkce
    )
    #expect(authURL.absoluteString.contains("code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"))
    #expect(authURL.absoluteString.contains("code_challenge_method=S256"))

    let tokens = try await client.exchangeCode(
      connectorID: "linear",
      tokenEndpoint: meta.tokenEndpoint,
      clientID: "client-abc",
      redirectURI: "brok://oauth/callback",
      code: "code-xyz",
      codeVerifier: pkce.codeVerifier
    )
    #expect(tokens.accessToken == "tok-access-123")
    let loaded = try await client.loadTokens(connectorID: "linear")
    #expect(loaded?.refreshToken == "tok-refresh-456")
  }

  @Test("MCPClient initializes, lists tools into ToolCatalog, and wraps tool call outputs as untrusted")
  func mcpClientSyncAndCall() async throws {
    let initResp = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2024-11-05"}}"#
    let listResp = #"{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"linear_get_issue","description":"Read issue"},{"name":"linear_create_issue","description":"Create issue"}]}}"#
    let callResp = #"{"jsonrpc":"2.0","id":3,"result":{"content":[{"type":"text","text":"Issue LIN-42: Fix build"}]}}"#

    let http = MockConnectorHTTP(responses: [
      ConnectorHTTPResponse(statusCode: 200, headers: ["Mcp-Session-Id": "mcp-s1"], body: Data(initResp.utf8)),
      ConnectorHTTPResponse(statusCode: 200, body: Data(listResp.utf8)),
      ConnectorHTTPResponse(statusCode: 200, body: Data(callResp.utf8)),
    ])
    let transport = HTTPMCPTransport(
      endpoint: URL(string: "https://mcp.example.com/mcp")!,
      bearerToken: "tok-1",
      http: http
    )
    let mcp = MCPClient(serverID: "linear", transport: transport)
    let catalog = ToolCatalog()

    let tools = try await mcp.syncIntoCatalog(catalog, connectorName: "Linear", serverGuide: "Use teamKey")
    #expect(tools.count == 2)
    #expect(tools[0].risk == .readOnly)
    #expect(tools[1].risk == .externalCommit)
    #expect(await catalog.totalToolCount() == 2)

    let output = try await mcp.callTool(name: "linear_get_issue", arguments: ["id": "LIN-42"])
    #expect(output.isExternalUntrusted)
    #expect(output.content.contains("LIN-42"))
  }

  @Test("ComposioClient sends x-api-key, discovers tools, and executes action")
  func composioClientFlow() async throws {
    let listJSON = #"{"items":[{"slug":"GITHUB_LIST_ISSUES","description":"List issues","toolkit":{"slug":"github"}}]}"#
    let execJSON = #"{"successful":true,"data":{"count":3}}"#
    let http = MockConnectorHTTP(responses: [
      ConnectorHTTPResponse(statusCode: 200, body: Data(listJSON.utf8)),
      ConnectorHTTPResponse(statusCode: 200, body: Data(execJSON.utf8)),
    ])
    let vault = InMemorySecretVault(initial: [ComposioClient.secretAccountKey: "comp-secret-key"])
    let client = ComposioClient(http: http, secretStore: vault)

    let catalog = ToolCatalog()
    let tools = try await client.syncIntoCatalog(catalog, toolkits: ["github"])
    #expect(tools.count == 1)
    #expect(tools[0].risk == .readOnly)

    let output = try await client.executeAction(toolSlug: "GITHUB_LIST_ISSUES", arguments: ["repo": "brok-bot"])
    #expect(output.isExternalUntrusted)
    #expect(output.content.contains("\"count\":3"))

    let reqs = await http.requests
    #expect(reqs[0].value(forHTTPHeaderField: "x-api-key") == "comp-secret-key")
  }

  @Test("BrowserIPCSocketServer and BrowserIPCSocketClient round-trip over Unix domain socket")
  func browserIPCRoundTrip() async throws {
    // Keep path short so sockaddr_un.sun_path (< 104 bytes) never truncates on macOS
    let sockURL = URL(fileURLWithPath: "/tmp/brok-ipc-\(UUID().uuidString.prefix(8)).sock")
    defer { unlink(sockURL.path) }

    let server = BrowserIPCSocketServer(socketURL: sockURL) { req in
      BrowserIPCResponse(
        ok: true,
        output: UntrustedToolOutput(source: "local-webkit", content: "Snapshot for \(req.sessionID)")
      )
    }
    try await server.start()

    let client = BrowserIPCSocketClient(socketURL: sockURL)
    let response = try client.send(BrowserIPCRequest(sessionID: "tab-9", action: .snapshot))
    #expect(response.ok)
    #expect(response.output?.content == "Snapshot for tab-9")

    await server.stop()
  }

  @Test("UpdateFeedParser compares semver and parses GitHub Releases & Sparkle Appcast XML")
  func updateFeedParsing() throws {
    let v010 = SemanticVersion("0.1.0")!
    let v020Beta = SemanticVersion("v0.2.0-beta.1")!
    let v020 = SemanticVersion("v0.2.0")!
    #expect(v010 < v020Beta)
    #expect(v020Beta < v020)

    let githubJSON = """
    [
      {
        "tag_name": "v0.2.0",
        "name": "Brok Bot 0.2.0",
        "body": "Faster memory recall. sha256: \(String(repeating: "a", count: 64))",
        "draft": false,
        "prerelease": false,
        "html_url": "https://github.com/sam-eer12/brok-bot/releases/tag/v0.2.0",
        "assets": [
          {
            "name": "Brok-0.2.0-macOS.zip",
            "browser_download_url": "https://github.com/sam-eer12/brok-bot/releases/download/v0.2.0/Brok-0.2.0-macOS.zip"
          }
        ]
      }
    ]
    """
    let releases = try UpdateFeedParser.parseGitHubReleases(data: Data(githubJSON.utf8))
    #expect(releases.count == 1)
    #expect(releases[0].version == v020)
    #expect(releases[0].expectedSHA256 == String(repeating: "a", count: 64))

    let appcastXML = """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <item>
          <title>Version 0.3.0</title>
          <description>Release notes</description>
          <enclosure url="https://github.com/sam-eer12/brok-bot/releases/download/v0.3.0/Brok-0.3.0.zip" sparkle:shortVersionString="0.3.0" />
        </item>
      </channel>
    </rss>
    """
    let appcastItems = UpdateFeedParser.parseAppcastXML(data: Data(appcastXML.utf8))
    #expect(appcastItems.count == 1)
    #expect(appcastItems[0].version == SemanticVersion("0.3.0"))
  }

  @Test("Serein-derived Graphite dark and Paper light ThemeTokens meet >= 4.5:1 WCAG contrast")
  func themeContrastCompliance() {
    for tokens in [BrokThemeTokens.dark, BrokThemeTokens.light] {
      for pair in tokens.textPairs {
        let ratio = ThemeContrast.ratio(pair.foreground, pair.background)
        #expect(ratio >= 4.5, "Contrast too low for \(pair.name): \(ratio)")
      }
    }
  }
}
