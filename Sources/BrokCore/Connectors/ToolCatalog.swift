import Foundation

public struct ToolResolution: Equatable, Sendable {
  public var tool: ToolDefinition
  /// Populated once per `(sessionID, serverID)` when a tool from that server is first loaded/called.
  public var injectedServerGuide: String?

  public init(tool: ToolDefinition, injectedServerGuide: String? = nil) {
    self.tool = tool
    self.injectedServerGuide = injectedServerGuide
  }
}

/// Manages registered tools across native bridges, MCP servers, and BYO Composio.
/// Enforces Nod's 150-tool upfront prompt cap (`maxUpfrontToolNames = 150`); overflow tools are
/// discovered dynamically via `brok_find_tools` and resolved with first-load server guide injection
/// via `brok_call_tool`.
public actor ToolCatalog {
  public static let maxUpfrontToolNames = 150

  private var connectors: [String: ConnectorDescriptor] = [:]
  private var toolsByName: [String: ToolDefinition] = [:]
  private var orderedToolNames: [String] = []
  private var loadedGuideServersBySession: [String: Set<String>] = [:]

  public init() {}

  public func registerConnector(_ connector: ConnectorDescriptor) {
    connectors[connector.id] = connector
  }

  public func connectedAppIDs() -> Set<String> {
    Set(connectors.values.filter(\.isConnected).map(\.id))
  }

  public func registerTool(_ tool: ToolDefinition) {
    if toolsByName[tool.name] == nil {
      orderedToolNames.append(tool.name)
    }
    toolsByName[tool.name] = tool
  }

  public func registerTools(_ tools: [ToolDefinition]) {
    for tool in tools {
      registerTool(tool)
    }
  }

  /// Returns at most `maxUpfrontToolNames` (150) tool definitions for upfront prompt injection.
  public func upfrontTools() -> [ToolDefinition] {
    let slice = orderedToolNames.prefix(Self.maxUpfrontToolNames)
    return slice.compactMap { toolsByName[$0] }
  }

  public func totalToolCount() -> Int {
    orderedToolNames.count
  }

  /// Implements `brok_find_tools` for lazy discovery beyond the 150-tool upfront cap.
  public func findTools(query: String, limit: Int = 20) -> [ToolDefinition] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let capped = max(1, limit)
    if needle.isEmpty {
      return Array(orderedToolNames.compactMap { toolsByName[$0] }.prefix(capped))
    }
    let matches = orderedToolNames.compactMap { toolsByName[$0] }.filter { tool in
      tool.name.lowercased().contains(needle)
        || tool.description.lowercased().contains(needle)
        || tool.serverID.lowercased().contains(needle)
    }
    return Array(matches.prefix(capped))
  }

  /// Implements `brok_call_tool` resolution, injecting the server's usage guide on first load in `sessionID`.
  public func resolveToolCall(name: String, sessionID: String) -> ToolResolution? {
    guard let tool = toolsByName[name] else { return nil }
    var loaded = loadedGuideServersBySession[sessionID] ?? []
    var guideToInject: String? = nil
    if !loaded.contains(tool.serverID) {
      loaded.insert(tool.serverID)
      loadedGuideServersBySession[sessionID] = loaded
      if let guide = connectors[tool.serverID]?.serverGuide, !guide.isEmpty {
        guideToInject = guide
      }
    }
    return ToolResolution(tool: tool, injectedServerGuide: guideToInject)
  }

  public func resetSessionGuides(_ sessionID: String) {
    loadedGuideServersBySession.removeValue(forKey: sessionID)
  }
}
