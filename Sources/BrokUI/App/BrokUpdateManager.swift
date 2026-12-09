import AppKit
import BrokCore
import CryptoKit
import Foundation
import Observation

public protocol ReleaseFetcher: Sendable {
  func fetchReleases() async throws -> [BrokReleaseInfo]
  func downloadArchive(from url: URL) async throws -> Data
}

public struct GitHubReleaseFetcher: ReleaseFetcher {
  private let feedURL: URL
  private let session: URLSession

  public init(
    feedURL: URL = UpdateFeedParser.githubReleasesURL,
    session: URLSession = .shared
  ) {
    self.feedURL = feedURL
    self.session = session
  }

  public func fetchReleases() async throws -> [BrokReleaseInfo] {
    var req = URLRequest(url: feedURL)
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("BrokBot-Updater/1.0", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await session.data(for: req)
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw URLError(.badServerResponse)
    }
    if feedURL.pathExtension.lowercased() == "xml" {
      return UpdateFeedParser.parseAppcastXML(data: data)
    }
    return try UpdateFeedParser.parseGitHubReleases(data: data)
  }

  public func downloadArchive(from url: URL) async throws -> Data {
    let (data, response) = try await session.data(from: url)
    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
      throw URLError(.badServerResponse)
    }
    return data
  }
}

public enum UpdateState: Equatable, Sendable {
  case idle
  case checking
  case upToDate
  case available(BrokReleaseInfo)
  case downloading(BrokReleaseInfo, progress: Double)
  case readyToInstall(BrokReleaseInfo, stagedAppURL: URL)
  case failed(String)

  public var pendingRelease: BrokReleaseInfo? {
    switch self {
    case .available(let info), .downloading(let info, _), .readyToInstall(let info, _):
      return info
    case .idle, .checking, .upToDate, .failed:
      return nil
    }
  }

  public var isReadyToInstall: Bool {
    if case .readyToInstall = self { return true }
    return false
  }
}

/// Manages checking, downloading, verifying, and installing Brok Bot updates from
/// `sam-eer12/brok-bot` GitHub Releases, with Serein-style Settings & Menu Bar controls.
@MainActor
@Observable
public final class BrokUpdateManager {
  private enum Keys {
    static let checksAutomatically = "brok.updates.checksAutomatically"
    static let checkFrequency = "brok.updates.checkFrequency"
    static let downloadsAutomatically = "brok.updates.downloadsAutomatically"
    static let installsOnQuit = "brok.updates.installsAutomaticallyOnQuit"
    static let includePrereleases = "brok.updates.includePrereleases"
    static let skippedVersion = "brok.updates.skippedVersion"
    static let lastCheckedAt = "brok.updates.lastCheckedAt"
  }

  public let currentVersion: SemanticVersion
  public var state: UpdateState = .idle

  public var checksAutomatically: Bool {
    didSet {
      defaults.set(checksAutomatically, forKey: Keys.checksAutomatically)
      if !checksAutomatically { downloadsAutomatically = false }
    }
  }

  public var checkFrequency: UpdateCheckFrequency {
    didSet { defaults.set(checkFrequency.rawValue, forKey: Keys.checkFrequency) }
  }

  public var downloadsAutomatically: Bool {
    didSet { defaults.set(downloadsAutomatically, forKey: Keys.downloadsAutomatically) }
  }

  public var installsAutomaticallyOnQuit: Bool {
    didSet { defaults.set(installsAutomaticallyOnQuit, forKey: Keys.installsOnQuit) }
  }

  public var includePrereleases: Bool {
    didSet { defaults.set(includePrereleases, forKey: Keys.includePrereleases) }
  }

  public var skippedVersion: String? {
    didSet { defaults.set(skippedVersion, forKey: Keys.skippedVersion) }
  }

  public private(set) var lastCheckedAt: Date?

  private let defaults: UserDefaults
  private let fetcher: any ReleaseFetcher
  private let stagingRoot: URL

  public init(
    currentVersion: SemanticVersion = BrokUpdateManager.bundleVersion(),
    defaults: UserDefaults = .standard,
    fetcher: any ReleaseFetcher = GitHubReleaseFetcher(),
    stagingRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("brok-updates", isDirectory: true)
  ) {
    self.currentVersion = currentVersion
    self.defaults = defaults
    self.fetcher = fetcher
    self.stagingRoot = stagingRoot

    self.checksAutomatically = defaults.object(forKey: Keys.checksAutomatically) as? Bool ?? true
    let freqRaw = defaults.string(forKey: Keys.checkFrequency) ?? UpdateCheckFrequency.daily.rawValue
    self.checkFrequency = UpdateCheckFrequency(rawValue: freqRaw) ?? .daily
    self.downloadsAutomatically = defaults.bool(forKey: Keys.downloadsAutomatically)
    self.installsAutomaticallyOnQuit = defaults.bool(forKey: Keys.installsOnQuit)
    self.includePrereleases = defaults.bool(forKey: Keys.includePrereleases)
    self.skippedVersion = defaults.string(forKey: Keys.skippedVersion)
    let ts = defaults.double(forKey: Keys.lastCheckedAt)
    self.lastCheckedAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
  }

  public static func bundleVersion() -> SemanticVersion {
    let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    return SemanticVersion(short) ?? SemanticVersion(major: 0, minor: 1, patch: 0)
  }

  public static var displayVersion: String {
    let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !build.isEmpty else {
      return short
    }
    return build == short ? short : "\(short) (\(build))"
  }

  public func shouldPerformScheduledCheck(now: Date = Date()) -> Bool {
    guard checksAutomatically, let interval = checkFrequency.intervalSeconds else { return false }
    guard let lastCheckedAt else { return true }
    return now.timeIntervalSince(lastCheckedAt) >= interval
  }

  public func performLaunchCheckIfNeeded() async {
    guard shouldPerformScheduledCheck() else { return }
    await checkForUpdates(userInitiated: false)
  }

  public func checkForUpdates(userInitiated: Bool = true) async {
    state = .checking
    do {
      let releases = try await fetcher.fetchReleases()
      let now = Date()
      lastCheckedAt = now
      defaults.set(now.timeIntervalSince1970, forKey: Keys.lastCheckedAt)

      let eligible = releases.filter { includePrereleases || !$0.isPrerelease }
      guard let latest = eligible.first, latest.version > currentVersion else {
        state = .upToDate
        return
      }
      if !userInitiated, skippedVersion == latest.version.description {
        state = .upToDate
        return
      }
      state = .available(latest)
      if downloadsAutomatically, latest.downloadURL != nil {
        await downloadAvailableUpdate()
      }
    } catch {
      state = .failed(error.localizedDescription)
    }
  }

  public func downloadAvailableUpdate() async {
    guard let info = state.pendingRelease else { return }
    guard let url = info.downloadURL else {
      NSWorkspace.shared.open(info.releasePageURL)
      return
    }

    state = .downloading(info, progress: 0.25)
    do {
      let archiveData = try await fetcher.downloadArchive(from: url)
      if let expected = info.expectedSHA256?.lowercased() {
        let actual = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
          state = .failed("Update SHA-256 verification failed.")
          return
        }
      }

      try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
      let zipURL = stagingRoot.appendingPathComponent("Brok-\(info.version.description).zip")
      try archiveData.write(to: zipURL)

      let extractDir = stagingRoot.appendingPathComponent(info.version.description, isDirectory: true)
      try? FileManager.default.removeItem(at: extractDir)
      try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      proc.arguments = ["-xk", zipURL.path, extractDir.path]
      try proc.run()
      proc.waitUntilExit()
      guard proc.terminationStatus == 0 else {
        state = .failed("Failed to extract update archive.")
        return
      }

      let stagedApp = Self.locateAppBundle(in: extractDir) ?? extractDir
      state = .readyToInstall(info, stagedAppURL: stagedApp)
    } catch {
      state = .failed(error.localizedDescription)
    }
  }

  public func installAndRelaunch(activeTaskCount: Int) async {
    guard case .readyToInstall(let info, let stagedAppURL) = state else {
      if let pending = state.pendingRelease {
        await downloadAvailableUpdate()
        if case .readyToInstall = state {
          await installAndRelaunch(activeTaskCount: activeTaskCount)
        } else {
          NSWorkspace.shared.open(pending.releasePageURL)
        }
      } else {
        await checkForUpdates(userInitiated: true)
      }
      return
    }

    if activeTaskCount > 0 {
      let alert = NSAlert()
      alert.messageText = activeTaskCount == 1 ? "1 task is still running" : "\(activeTaskCount) tasks are still running"
      alert.informativeText =
        "Installing Brok Bot \(info.version.description) restarts the app and stops active turns. If you wait, the update installs when you quit."
      alert.addButton(withTitle: "Restart and update")
      alert.addButton(withTitle: "Later")
      guard alert.runModal() == .alertFirstButtonReturn else { return }
    }

    let currentAppURL = Bundle.main.bundleURL
    if currentAppURL.pathExtension == "app",
       stagedAppURL.pathExtension == "app",
       FileManager.default.isWritableFile(atPath: currentAppURL.deletingLastPathComponent().path)
    {
      let backupURL = currentAppURL.deletingLastPathComponent()
        .appendingPathComponent("Brok.app.previous")
      try? FileManager.default.removeItem(at: backupURL)
      try? FileManager.default.moveItem(at: currentAppURL, to: backupURL)
      try? FileManager.default.copyItem(at: stagedAppURL, to: currentAppURL)
      let config = NSWorkspace.OpenConfiguration()
      config.createsNewApplicationInstance = true
      _ = try? await NSWorkspace.shared.openApplication(at: currentAppURL, configuration: config)
      NSApp.terminate(nil)
    } else {
      NSWorkspace.shared.activateFileViewerSelecting([stagedAppURL])
    }
  }

  public func skipAvailableVersion() {
    if let pending = state.pendingRelease {
      skippedVersion = pending.version.description
    }
    state = .upToDate
  }

  private static func locateAppBundle(in directory: URL) -> URL? {
    let contents = (try? FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )) ?? []
    return contents.first { $0.pathExtension == "app" }
  }
}
