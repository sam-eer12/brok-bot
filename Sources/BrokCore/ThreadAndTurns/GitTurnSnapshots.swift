import Foundation

public enum GitSnapshotError: Error, LocalizedError, Sendable {
  case notAGitRepository(URL)
  case commandFailed(String)

  public var errorDescription: String? {
    switch self {
    case .notAGitRepository(let url):
      return "Directory is not a Git repository: \(url.path)"
    case .commandFailed(let message):
      return "Git snapshot command failed: \(message)"
    }
  }
}

/// Turn-level Git snapshots stored under `refs/brok/turns/<turnID>` for one-click Undo Turn
/// without polluting the user's branch history.
public struct GitTurnSnapshots: Sendable {
  public init() {}

  public func refName(for turnID: String) -> String {
    let sanitized = turnID.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
    return "\(BrokPaths.turnSnapshotRefPrefix)\(sanitized)"
  }

  public func createSnapshot(turnID: String, in repoURL: URL) throws -> String {
    guard FileManager.default.fileExists(atPath: repoURL.appendingPathComponent(".git").path) else {
      throw GitSnapshotError.notAGitRepository(repoURL)
    }

    let ref = refName(for: turnID)
    let tempIndex = FileManager.default.temporaryDirectory
      .appendingPathComponent("brok-git-index-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tempIndex) }

    var env = ProcessInfo.processInfo.environment
    env["GIT_INDEX_FILE"] = tempIndex.path

    // Seed temporary index from HEAD if present, then stage all working tree changes without touching real index.
    _ = try? runGit(["read-tree", "HEAD"], in: repoURL, environment: env)
    try runGit(["add", "-A"], in: repoURL, environment: env)
    let treeSHA = try runGit(["write-tree"], in: repoURL, environment: env).trimmingCharacters(in: .whitespacesAndNewlines)

    var commitArgs = ["commit-tree", treeSHA, "-m", "Brok snapshot for turn \(turnID)"]
    if let headSHA = try? runGit(["rev-parse", "--verify", "HEAD"], in: repoURL, environment: env)
      .trimmingCharacters(in: .whitespacesAndNewlines),
       !headSHA.isEmpty
    {
      commitArgs.append(contentsOf: ["-p", headSHA])
    }
    let commitSHA = try runGit(commitArgs, in: repoURL, environment: env).trimmingCharacters(in: .whitespacesAndNewlines)
    try runGit(["update-ref", ref, commitSHA], in: repoURL, environment: env)
    return ref
  }

  public func listSnapshots(in repoURL: URL) throws -> [String] {
    let output = try runGit(["for-each-ref", "--format=%(refname)", BrokPaths.turnSnapshotRefPrefix], in: repoURL)
    return output
      .split(separator: "\n")
      .map(String.init)
      .filter { !$0.isEmpty }
  }

  public func restoreSnapshot(turnID: String, in repoURL: URL) throws {
    let ref = refName(for: turnID)
    try runGit(["read-tree", "--reset", "-u", ref], in: repoURL)
  }

  @discardableResult
  private func runGit(
    _ arguments: [String],
    in directory: URL,
    environment: [String: String]? = nil
  ) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = directory
    if let environment {
      process.environment = environment
    }
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr

    try process.run()
    process.waitUntilExit()

    let outData = stdout.fileHandleForReading.readDataToEndOfFile()
    let errData = stderr.fileHandleForReading.readDataToEndOfFile()

    if process.terminationStatus != 0 {
      let msg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw GitSnapshotError.commandFailed(msg.isEmpty ? "exit \(process.terminationStatus)" : msg)
    }
    return String(decoding: outData, as: UTF8.self)
  }
}
