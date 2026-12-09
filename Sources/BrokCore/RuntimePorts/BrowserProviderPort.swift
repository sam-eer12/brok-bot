import Foundation

public struct BrowserSessionScope: Sendable, Codable, Equatable {
  public var sessionID: String
  public var agentID: String
  public var taskID: String?
  public var headless: Bool
  public var initialURL: URL?

  public init(
    sessionID: String = UUID().uuidString,
    agentID: String,
    taskID: String? = nil,
    headless: Bool = false,
    initialURL: URL? = nil
  ) {
    self.sessionID = sessionID
    self.agentID = agentID
    self.taskID = taskID
    self.headless = headless
    self.initialURL = initialURL
  }
}

public struct BrowserSessionHandle: Sendable, Codable, Equatable, Hashable {
  public var sessionID: String
  public var providerID: String
  public var takeoverURL: URL?

  public init(sessionID: String, providerID: String, takeoverURL: URL? = nil) {
    self.sessionID = sessionID
    self.providerID = providerID
    self.takeoverURL = takeoverURL
  }
}

public enum BrowserToolAction: Sendable, Codable, Equatable {
  case navigate(url: String)
  case snapshot
  case click(selectorOrRef: String)
  case type(selectorOrRef: String, text: String, submit: Bool)
  case scroll(deltaX: Double, deltaY: Double)
  case evaluateReadOnly(script: String)
}

/// Output from an external browser, computer, or MCP tool. Always tagged with origin source
/// and flagged `isExternalUntrusted = true` so it can be wrapped in `<untrusted_data>`.
public struct UntrustedToolOutput: Sendable, Codable, Equatable {
  public var source: String
  public var content: String
  public var mimeType: String
  public var isExternalUntrusted: Bool
  public var metadata: [String: String]

  public init(
    source: String,
    content: String,
    mimeType: String = "text/plain",
    isExternalUntrusted: Bool = true,
    metadata: [String: String] = [:]
  ) {
    self.source = source
    self.content = content
    self.mimeType = mimeType
    self.isExternalUntrusted = isExternalUntrusted
    self.metadata = metadata
  }
}

/// Descriptor for future v2 Cloud Browser endpoints (Browserbase, Steel, remote Chromium CDP).
public struct RemoteCDPBrowserEndpoint: Sendable, Codable, Equatable {
  public var providerName: String
  public var webSocketURL: URL
  public var supportsLiveTakeoverStream: Bool

  public init(providerName: String, webSocketURL: URL, supportsLiveTakeoverStream: Bool = true) {
    self.providerName = providerName
    self.webSocketURL = webSocketURL
    self.supportsLiveTakeoverStream = supportsLiveTakeoverStream
  }
}

/// SEAM 2A: Decouples Browser automation from local WebKit vs. 24/7 Cloud Browser.
public protocol BrowserProviderPort: Sendable {
  var id: String { get }
  var supportsInteractiveTakeover: Bool { get }
  func openSession(scope: BrowserSessionScope) async throws -> BrowserSessionHandle
  func execute(action: BrowserToolAction, in session: BrowserSessionHandle) async throws -> UntrustedToolOutput
  func closeSession(_ session: BrowserSessionHandle) async throws
}
