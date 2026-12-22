import Foundation
import Testing
@testable import BrokCore
@testable import BrokProviders

@Suite("Provider Integration: Native Files and VMs")
struct Part1And2IntegrationTests {
  @Test("Native AppleScript passes arguments after the option terminator")
  func nativeScriptArguments() throws {
    let script = "on run argv\nreturn item 1 of argv\nend run"
    let value = "-example"
    let output = try NativeMailBridge.runAppleScript(script, arguments: [value])
    #expect(output.trimmingCharacters(in: .newlines) == value)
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
}
