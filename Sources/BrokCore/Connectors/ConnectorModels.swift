import Foundation

public enum ConnectorKind: String, Codable, Sendable, Equatable {
  case nativeMacOS
  case mcpOAuth21PKCE
  case mcpPersonalAccessToken
  case mcpStdio
  case composioBYO
}

public enum NativeMacApp: String, Codable, CaseIterable, Sendable, Equatable {
  case mail
  case calendar
  case reminders
  case imessage
  case localFiles = "local-files"
}

public struct ConnectorDescriptor: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var kind: ConnectorKind
  public var isConnected: Bool
  public var serverGuide: String?
  public var endpointURL: URL?

  public init(
    id: String,
    name: String,
    kind: ConnectorKind,
    isConnected: Bool = false,
    serverGuide: String? = nil,
    endpointURL: URL? = nil
  ) {
    self.id = id
    self.name = name
    self.kind = kind
    self.isConnected = isConnected
    self.serverGuide = serverGuide
    self.endpointURL = endpointURL
  }
}

public struct ToolDefinition: Codable, Equatable, Identifiable, Sendable {
  public var id: String { name }
  public var name: String
  public var serverID: String
  public var description: String
  public var inputSchema: JSONValue
  public var risk: ToolActionRisk

  public init(
    name: String,
    serverID: String,
    description: String,
    inputSchema: JSONValue = .object(["type": .string("object"), "properties": .object([:])]),
    risk: ToolActionRisk = .readOnly
  ) {
    self.name = name
    self.serverID = serverID
    self.description = description
    self.inputSchema = inputSchema
    self.risk = risk
  }
}
