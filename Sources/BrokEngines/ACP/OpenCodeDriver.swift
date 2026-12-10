import BrokCore
import Foundation

public struct OpenCodeLaunchSpec: Equatable, Sendable {
  public var executablePath: String
  public var arguments: [String]
  public var environment: [String: String]
  public var mcpServers: [[String: JSONValue]]
}

/// Configures headless `opencode acp` turns with Keychain BYOK providers injected via
/// `OPENCODE_CONFIG_CONTENT`, `.env` reads denied, project hooks isolated (`OPENCODE_PURE=1`),
/// and `brok-browser-mcp` attached.
public struct OpenCodeDriver: Sendable {
  public static let dialect = ACPDialect(
    driverID: "opencode",
    model: .configOption("model"),
    effortOption: "effort"
  )

  /// OpenCode takes the last matching pattern; keys serialize sorted so `*.env.example` wins.
  public static let envReadPermission: [String: String] = [
    "*": "allow",
    "*.env": "deny",
    "*.env.*": "deny",
    "*.env.example": "allow",
  ]

  public init() {}

  public static func buildConfigJSON(
    permission: [String: Any],
    stablePrompt: String,
    providerBlock: Any? = nil
  ) -> String {
    var config: [String: Any] = [
      "$schema": "https://opencode.ai/config.json",
      "permission": permission,
      "share": "disabled",
      "autoupdate": false,
      "plugin": [String](),
      "instructions": [String](),
      "agent": [
        "build": [
          "prompt": stablePrompt,
          "permission": permission,
        ],
      ],
    ]

    if let providerBlock {
      config["provider"] = providerBlock
    }

    let data = (try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])) ?? Data()
    return String(decoding: data, as: UTF8.self)
  }

  public static func buildConfigJSON(
    stablePrompt: String,
    allowWrite: Bool = true,
    allowBash: Bool = true,
    providers: [String: [String: Any]] = [:]
  ) -> String {
    var permission: [String: Any] = [
      "read": envReadPermission,
      "edit": allowWrite ? "allow" : "deny",
      "bash": allowBash ? "allow" : "deny",
      "webfetch": "deny",
      "websearch": "deny",
      "external_directory": "deny",
    ]

    if !allowWrite {
      permission["write"] = "deny"
    }

    return buildConfigJSON(
      permission: permission,
      stablePrompt: stablePrompt,
      providerBlock: providers.isEmpty ? nil : providers
    )
  }

  public static func isolationEnvironment(configJSON: String, configFolder: URL) -> [String: String] {
    [
      "OPENCODE_CONFIG_CONTENT": configJSON,
      "OPENCODE_DISABLE_PROJECT_CONFIG": "1",
      "OPENCODE_DISABLE_CLAUDE_CODE": "1",
      "OPENCODE_DISABLE_EXTERNAL_SKILLS": "1",
      "OPENCODE_PURE": "1",
      "OPENCODE_CONFIG_DIR": configFolder.path,
    ]
  }

  public static func launchSpec(
    executablePath: String = "/opt/homebrew/bin/opencode",
    configFolder: URL,
    stablePrompt: String,
    providers: [String: [String: Any]] = [:],
    browserMCPBinaryPath: String? = nil,
    allowWrite: Bool = true,
    allowBash: Bool = true
  ) -> OpenCodeLaunchSpec {
    let configJSON = buildConfigJSON(
      stablePrompt: stablePrompt,
      allowWrite: allowWrite,
      allowBash: allowBash,
      providers: providers
    )
    let env = isolationEnvironment(configJSON: configJSON, configFolder: configFolder)

    var mcpServers: [[String: JSONValue]] = []
    if let mcpPath = browserMCPBinaryPath, !mcpPath.isEmpty {
      mcpServers.append([
        "name": .string("brok-browser"),
        "command": .string(mcpPath),
        "args": .array([]),
      ])
    }

    return OpenCodeLaunchSpec(
      executablePath: executablePath,
      arguments: ["acp"],
      environment: env,
      mcpServers: mcpServers
    )
  }
}
