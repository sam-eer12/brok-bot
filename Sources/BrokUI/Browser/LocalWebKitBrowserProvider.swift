import BrokCore
import Foundation
import WebKit

public enum LocalBrowserError: Error, LocalizedError, Sendable {
  case sessionNotFound(String)
  case invalidURL(String)
  case missingPageKitScript
  case evaluationFailed(String)

  public var errorDescription: String? {
    switch self {
    case .sessionNotFound(let id): return "Browser session '\(id)' not found."
    case .invalidURL(let raw): return "Invalid URL: \(raw)"
    case .missingPageKitScript: return "Bundled PageKit.js script could not be loaded."
    case .evaluationFailed(let msg): return "WebKit evaluation failed: \(msg)"
    }
  }
}

@MainActor
private final class WebKitSessionStore {
  private var webViews: [String: WKWebView] = [:]

  func open(sessionID: String, initialURL: URL?) -> WKWebView {
    if let existing = webViews[sessionID] {
      return existing
    }
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
    webViews[sessionID] = webView
    if let initialURL {
      webView.load(URLRequest(url: initialURL))
    }
    return webView
  }

  func webView(for sessionID: String) -> WKWebView? {
    webViews[sessionID]
  }

  func close(sessionID: String) {
    webViews.removeValue(forKey: sessionID)
  }

  func evaluate(_ script: String, in sessionID: String) async throws -> String {
    guard let webView = webViews[sessionID] else {
      throw LocalBrowserError.sessionNotFound(sessionID)
    }
    let result = try await webView.evaluateJavaScript(script)
    if let str = result as? String {
      return str
    }
    if let data = try? JSONSerialization.data(withJSONObject: result ?? NSNull()) {
      return String(decoding: data, as: UTF8.self)
    }
    return String(describing: result ?? "")
  }
}

/// Host-only private credential fill helper so saved passwords in `SecretStorePort`
/// never enter LLM prompts or transcripts.
public enum PrivateVaultSignIn {
  @MainActor
  public static func fillPassword(
    accountKey: String,
    selector: String,
    secretStore: any SecretStorePort,
    in webView: WKWebView
  ) async throws {
    guard let secret = try await secretStore.getSecret(forAccount: accountKey), !secret.isEmpty else {
      return
    }
    let encodedSelector = try encodeJSString(selector)
    let encodedSecret = try encodeJSString(secret)
    let script = """
    (() => {
      const el = document.querySelector(\(encodedSelector));
      if (!el) return false;
      el.focus();
      el.value = \(encodedSecret);
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
      return true;
    })();
    """
    _ = try await webView.evaluateJavaScript(script)
  }

  private static func encodeJSString(_ value: String) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: [value])
    let arrayStr = String(decoding: data, as: UTF8.self)
    return String(arrayStr.dropFirst().dropLast())
  }
}

/// Local macOS WebKit browser provider conforming to Seam 2A (`BrowserProviderPort`).
public actor LocalWebKitBrowserProvider: BrowserProviderPort {
  public nonisolated let id = "local-webkit"
  public nonisolated let supportsInteractiveTakeover = true

  private let store: WebKitSessionStore
  private var ipcServer: BrowserIPCSocketServer?

  @MainActor
  public init() {
    self.store = WebKitSessionStore()
  }

  public func startIPCServer(socketURL: URL = BrokPaths.defaultPaths.browserIPCSocketURL) async throws {
    if ipcServer != nil { return }
    let server = BrowserIPCSocketServer(socketURL: socketURL) { [weak self] request in
      guard let self else {
        return BrowserIPCResponse(ok: false, error: "Browser provider shut down.")
      }
      do {
        let handle = try await self.openSession(scope: BrowserSessionScope(
          sessionID: request.sessionID,
          agentID: "brok-browser-mcp"
        ))
        let output = try await self.execute(action: request.action, in: handle)
        return BrowserIPCResponse(ok: true, output: output)
      } catch {
        return BrowserIPCResponse(ok: false, error: error.localizedDescription)
      }
    }
    try await server.start()
    ipcServer = server
  }

  public func stopIPCServer() async {
    await ipcServer?.stop()
    ipcServer = nil
  }

  public func openSession(scope: BrowserSessionScope) async throws -> BrowserSessionHandle {
    _ = await store.open(sessionID: scope.sessionID, initialURL: scope.initialURL)
    return BrowserSessionHandle(sessionID: scope.sessionID, providerID: id, takeoverURL: nil)
  }

  public func execute(
    action: BrowserToolAction,
    in session: BrowserSessionHandle
  ) async throws -> UntrustedToolOutput {
    switch action {
    case .navigate(let rawURL):
      guard let url = URL(string: rawURL),
            let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http"
      else {
        throw LocalBrowserError.invalidURL(rawURL)
      }
      await MainActor.run {
        if let webView = store.webView(for: session.sessionID) {
          webView.load(URLRequest(url: url))
        }
      }
      return UntrustedToolOutput(source: "local-webkit", content: "Navigated to \(url.absoluteString)")

    case .snapshot:
      guard let pageKit = BrokBundledResources.pageKitScript() else {
        throw LocalBrowserError.missingPageKitScript
      }
      _ = try await store.evaluate(pageKit, in: session.sessionID)
      let json = try await store.evaluate("window.__brokPageAX.snapshot(120);", in: session.sessionID)
      return UntrustedToolOutput(source: "local-webkit", content: json, mimeType: "application/json")

    case .click(let selectorOrRef):
      let arg = try Self.jsonLiteral(selectorOrRef)
      let res = try await store.evaluate("window.__brokPageAX.click(\(arg));", in: session.sessionID)
      return UntrustedToolOutput(source: "local-webkit", content: res, mimeType: "application/json")

    case .type(let selectorOrRef, let text, let submit):
      let targetArg = try Self.jsonLiteral(selectorOrRef)
      let textArg = try Self.jsonLiteral(text)
      let res = try await store.evaluate(
        "window.__brokPageAX.type(\(targetArg), \(textArg), \(submit ? "true" : "false"));",
        in: session.sessionID
      )
      return UntrustedToolOutput(source: "local-webkit", content: res, mimeType: "application/json")

    case .scroll(let dx, let dy):
      let res = try await store.evaluate(
        "window.scrollBy(\(dx), \(dy)); JSON.stringify({x: window.scrollX, y: window.scrollY});",
        in: session.sessionID
      )
      return UntrustedToolOutput(source: "local-webkit", content: res, mimeType: "application/json")

    case .evaluateReadOnly(let script):
      let res = try await store.evaluate(script, in: session.sessionID)
      return UntrustedToolOutput(source: "local-webkit", content: res)
    }
  }

  public func closeSession(_ session: BrowserSessionHandle) async throws {
    await store.close(sessionID: session.sessionID)
  }

  private static func jsonLiteral(_ value: String) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: [value])
    let arrayStr = String(decoding: data, as: UTF8.self)
    return String(arrayStr.dropFirst().dropLast())
  }
}

/// Ready-to-wire Seam 2A stub for future v2 24/7 Cloud Browser endpoints (Browserbase / Steel / CDP).
public actor RemoteCDPBrowserProviderStub: BrowserProviderPort {
  public nonisolated let id: String
  public nonisolated let supportsInteractiveTakeover: Bool
  public let endpoint: RemoteCDPBrowserEndpoint

  public init(endpoint: RemoteCDPBrowserEndpoint) {
    self.endpoint = endpoint
    self.id = "remote-cdp:\(endpoint.providerName)"
    self.supportsInteractiveTakeover = endpoint.supportsLiveTakeoverStream
  }

  public func openSession(scope: BrowserSessionScope) async throws -> BrowserSessionHandle {
    BrowserSessionHandle(
      sessionID: scope.sessionID,
      providerID: id,
      takeoverURL: endpoint.webSocketURL
    )
  }

  public func execute(
    action: BrowserToolAction,
    in session: BrowserSessionHandle
  ) async throws -> UntrustedToolOutput {
    UntrustedToolOutput(
      source: id,
      content: "Cloud CDP session \(session.sessionID) ready at \(endpoint.webSocketURL.absoluteString) for action \(action)."
    )
  }

  public func closeSession(_ session: BrowserSessionHandle) async throws {}
}
