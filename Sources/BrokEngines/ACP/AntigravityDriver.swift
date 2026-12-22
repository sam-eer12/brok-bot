import BrokCore
import Foundation

public struct AntigravityLaunchSpec: Equatable, Sendable {
  public var executablePath: String
  public var arguments: [String]
  public var environment: [String: String]
  public var mcpServers: [[String: JSONValue]]
}

public struct AntigravitySessionSummary: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var title: String
  public var workspacePath: String?
  public var updatedAtMs: Int64
}

/// Active driver for Antigravity CLI (`agy acp --stdio --sandbox --disable-telemetry --include-default-customizations=false`)
/// plus read-only watcher for `~/.gemini/antigravity/conversation_summaries.db`.
public struct AntigravityDriver: Sendable {
  public static let baseArguments: [String] = [
    "acp", "--stdio", "--sandbox", "--disable-telemetry", "--include-default-customizations=false",
  ]
  public static let telemetryEnvironment: [String: String] = ["AGY_DISABLE_TELEMETRY": "1"]

  public static let dialect = ACPDialect(
    driverID: "antigravity",
    model: .configOption("model"),
    effortOption: "thought_level"
  )

  public static func arguments(grantedWorkspaces: [String]) -> [String] {
    var args = baseArguments
    for workspace in grantedWorkspaces where !workspace.isEmpty {
      args.append("--add-dir")
      args.append(workspace)
    }
    return args
  }

  public static func defaultCandidatePaths(homeDirectory: String = NSHomeDirectory()) -> [String] {
    [
      "\(homeDirectory)/.local/bin/agy",
      "/opt/homebrew/bin/agy",
      "/usr/local/bin/agy",
      "/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
    ]
  }

  public static func discoverExecutable(
    homeDirectory: String = NSHomeDirectory(),
    isExecutable: @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) -> String? {
    for path in defaultCandidatePaths(homeDirectory: homeDirectory) {
      if isExecutable(path) {
        return path
      }
    }
    return nil
  }

  public static func launchSpec(
    executablePath: String,
    grantedWorkspaces: [String],
    browserMCPBinaryPath: String? = nil
  ) -> AntigravityLaunchSpec {
    let args = arguments(grantedWorkspaces: grantedWorkspaces)

    var mcpServers: [[String: JSONValue]] = []
    if let mcpPath = browserMCPBinaryPath, !mcpPath.isEmpty {
      mcpServers.append([
        "name": .string("brok-browser"),
        "command": .string(mcpPath),
        "args": .array([]),
      ])
    }

    return AntigravityLaunchSpec(
      executablePath: executablePath,
      arguments: args,
      environment: telemetryEnvironment,
      mcpServers: mcpServers
    )
  }
}

/// Read-only reader for Antigravity's local `conversation_summaries.db` so external CLI/IDE
/// sessions surface cleanly in Brok's Tasks & Projects shelf.
public actor AntigravitySessionWatcher {
  private let dbURL: URL

  public init(databaseURL: URL = BrokPaths.defaultPaths.antigravityConversationDBURL) {
    self.dbURL = databaseURL
  }

  public func readSummaries(limit: Int = 50) throws -> [AntigravitySessionSummary] {
    guard FileManager.default.fileExists(atPath: dbURL.path) else {
      return []
    }
    let db = try SQLiteDatabase(url: dbURL, readOnly: true)
    let rows = try db.query("""
      SELECT id, title, workspace_path, updated_at_ms
      FROM conversation_summaries
      ORDER BY updated_at_ms DESC
      LIMIT ?;
      """, bindings: [.integer(Int64(max(1, limit)))])

    return rows.compactMap { row in
      guard let id = row["id"]?.stringValue else { return nil }
      let title = row["title"]?.stringValue ?? "Untitled Session"
      let workspacePath = row["workspace_path"]?.stringValue
      let updatedAtMs = row["updated_at_ms"]?.intValue ?? 0
      return AntigravitySessionSummary(
        id: id,
        title: title,
        workspacePath: workspacePath,
        updatedAtMs: updatedAtMs
      )
    }
  }
}
