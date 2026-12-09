import CryptoKit
import Foundation
import Testing
@testable import BrokCore
@testable import BrokUI

private struct MockReleaseFetcher: ReleaseFetcher {
  let releases: [BrokReleaseInfo]
  let archiveData: Data

  func fetchReleases() async throws -> [BrokReleaseInfo] {
    releases
  }

  func downloadArchive(from url: URL) async throws -> Data {
    archiveData
  }
}

@Suite("Part 1 & 2 Integration: Updates, Native Files, VMs, and Settings Deep-Linking")
struct Part1And2IntegrationTests {
  @Test("BrokUpdateManager handles prerelease filtering, skipping, frequency gating, and SHA-256 verification")
  @MainActor
  func updateManagerLifecycle() async throws {
    let suiteName = "com.brokbot.tests.updates.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let beta = BrokReleaseInfo(
      version: SemanticVersion("0.3.0-beta.1")!,
      tagName: "v0.3.0-beta.1",
      title: "0.3.0 Beta 1",
      releaseNotes: "Preview",
      downloadURL: URL(string: "https://example.com/beta.zip"),
      releasePageURL: URL(string: "https://github.com/sam-eer12/brok-bot/releases/tag/v0.3.0-beta.1")!,
      isPrerelease: true
    )
    let stable = BrokReleaseInfo(
      version: SemanticVersion("0.2.0")!,
      tagName: "v0.2.0",
      title: "0.2.0",
      releaseNotes: "Stable release",
      downloadURL: URL(string: "https://example.com/brok.zip"),
      releasePageURL: URL(string: "https://github.com/sam-eer12/brok-bot/releases/tag/v0.2.0")!,
      expectedSHA256: String(repeating: "0", count: 64),
      isPrerelease: false
    )

    let manager = BrokUpdateManager(
      currentVersion: SemanticVersion("0.1.0")!,
      defaults: defaults,
      fetcher: MockReleaseFetcher(releases: [beta, stable], archiveData: Data("bad-zip".utf8))
    )

    #expect(manager.shouldPerformScheduledCheck())
    await manager.checkForUpdates(userInitiated: false)
    // Prerelease ignored by default -> selects 0.2.0
    #expect(manager.state == .available(stable))
    #expect(!manager.shouldPerformScheduledCheck())

    // Skipping 0.2.0 suppresses automatic check notification
    manager.skipAvailableVersion()
    await manager.checkForUpdates(userInitiated: false)
    #expect(manager.state == .upToDate)

    // Enabling prereleases surfaces 0.3.0-beta.1
    manager.includePrereleases = true
    await manager.checkForUpdates(userInitiated: true)
    #expect(manager.state == .available(beta))

    // SHA-256 mismatch is caught safely on download
    let badManager = BrokUpdateManager(
      currentVersion: SemanticVersion("0.1.0")!,
      defaults: defaults,
      fetcher: MockReleaseFetcher(releases: [stable], archiveData: Data("tampered".utf8))
    )
    await badManager.checkForUpdates(userInitiated: true)
    await badManager.downloadAvailableUpdate()
    if case .failed(let msg) = badManager.state {
      #expect(msg.contains("SHA-256"))
    } else {
      Issue.record("Expected SHA-256 verification failure")
    }
  }

  @Test("NativeLocalFilesBridge restricts read/list/write strictly to granted folders")
  func nativeLocalFilesBoundary() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("brok-files-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let bridge = NativeLocalFilesBridge(grantedRoots: [root])
    let targetFile = root.appendingPathComponent("notes.txt").path
    _ = try await bridge.writeFile(path: targetFile, content: "Hello Brok")
    let readBack = try await bridge.readFile(path: targetFile)
    #expect(readBack.content == "Hello Brok")
    #expect(readBack.isExternalUntrusted)

    await #expect(throws: NativeConnectorError.self) {
      try await bridge.readFile(path: root.appendingPathComponent("../etc/passwd").path)
    }
  }

  @Test("BuiltInLinuxVMProvider egress policy and checkpoint reset work deterministically")
  func virtualMachineEgressAndCheckpoints() async throws {
    let policy = NetworkEgressPolicy(allowDomains: ["github.com"], denyDomains: ["evil.github.com"])
    #expect(policy.allows(host: "api.github.com"))
    #expect(!policy.allows(host: "evil.github.com"))
    #expect(!policy.allows(host: "example.org"))

    let vmDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("brok-vm-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: vmDir) }

    let agentDir = vmDir.appendingPathComponent("brok-main", isDirectory: true)
    try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
    let diskURL = agentDir.appendingPathComponent("disk.img")
    try Data("clean-state".utf8).write(to: diskURL)

    let provider = BuiltInLinuxVMProvider(storageDirectory: vmDir, egressPolicy: policy)
    _ = try await provider.saveCheckpoint(for: "brok-main")

    // Mutate disk, then reset to checkpoint
    try Data("dirty-state".utf8).write(to: diskURL)
    try await provider.resetToCheckpoint(ComputerHandle(handleID: "h1", agentID: "brok-main", place: .builtInLinuxVM))
    let restored = try String(contentsOf: diskURL, encoding: .utf8)
    #expect(restored == "clean-state")
  }

  @Test("BrokAppState.openUpdateSettings deep-links directly to Settings -> Updates")
  @MainActor
  func appStateUpdateSettingsNavigation() throws {
    let state = try BrokAppState.makeLocalDefault(inMemoryForTesting: true)
    #expect(state.selectedSection == .chat)
    state.openUpdateSettings()
    #expect(state.selectedSection == .settings)
    #expect(state.selectedSettingsCategory == .updates)
  }
}
