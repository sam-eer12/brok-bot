import Foundation

/// Canonical filesystem paths for Brok Bot's local runtime state.
public struct BrokPaths: Sendable, Equatable {
  public static let bundleIdentifier = "com.brokbot.mac"
  public static let turnSnapshotRefPrefix = "refs/brok/turns/"
  public static let openCodeConfigDirectoryName = "engine-opencode-config"

  public let libraryRoot: URL

  public init(libraryRoot: URL) {
    self.libraryRoot = libraryRoot
  }

  public static var defaultPaths: BrokPaths {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
    let root = appSupport
      .appendingPathComponent("Brok", isDirectory: true)
      .appendingPathComponent("Library", isDirectory: true)
    return BrokPaths(libraryRoot: root)
  }

  public var workDatabaseURL: URL {
    libraryRoot.appendingPathComponent("work/work.sqlite", isDirectory: false)
  }

  public var memoryDatabaseURL: URL {
    libraryRoot.appendingPathComponent("memory/memory.sqlite", isDirectory: false)
  }

  public var usageDatabaseURL: URL {
    libraryRoot.appendingPathComponent("usage/usage.sqlite", isDirectory: false)
  }

  public var openCodeConfigDirectory: URL {
    libraryRoot.appendingPathComponent(Self.openCodeConfigDirectoryName, isDirectory: true)
  }

  public var antigravityConversationDBURL: URL {
    URL(fileURLWithPath: NSHomeDirectory())
      .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
  }

  public var browserIPCSocketURL: URL {
    libraryRoot.appendingPathComponent("run/browser-mcp.sock", isDirectory: false)
  }

  public var vmStorageDirectory: URL {
    libraryRoot.appendingPathComponent("vms", isDirectory: true)
  }

  public var transcribeModelsDirectory: URL {
    libraryRoot.appendingPathComponent("models/transcribe", isDirectory: true)
  }
}
