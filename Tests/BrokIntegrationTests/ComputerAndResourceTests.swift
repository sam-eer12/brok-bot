import Foundation
import Testing
@testable import BrokCore
@testable import BrokProviders

@Suite("Computer Providers and Bundled Resources")
struct ComputerAndResourceTests {
  @Test("HostMacComputerProvider enforces granted workspace roots and wraps output as untrusted")
  func hostMacComputerProviderWorkspaceBoundary() async throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("brok-host-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let provider = HostMacComputerProvider(grantedRoots: [tempRoot])
    let handle = try await provider.ensureStarted(for: "brok-main")

    let ok = try await provider.runCommand(
      SandboxedCommand(executable: "/bin/echo", arguments: ["hello-sandbox"], workingDirectory: tempRoot.path),
      on: handle
    )
    #expect(ok.isExternalUntrusted)
    #expect(ok.content.contains("hello-sandbox"))

    await #expect(throws: LocalComputerError.self) {
      try await provider.runCommand(
        SandboxedCommand(executable: "/bin/echo", arguments: ["escape"], workingDirectory: "/etc"),
        on: handle
      )
    }
  }

  @Test("SandboxedArtifactHTML enforces no-network CSP and bundled PageKit/Skills load cleanly")
  func sandboxedArtifactAndBundledResources() throws {
    let wrapped = SandboxedArtifactHTML.wrap(bodyHTML: "<h1>Hello Brok</h1>", isDark: true)
    #expect(wrapped.contains("default-src 'none'"))
    #expect(wrapped.contains("<h1>Hello Brok</h1>"))

    let pageKit = BrokBundledResources.pageKitScript()
    #expect(pageKit != nil)
    #expect(pageKit!.contains("__brokPageAX"))

    let skills = BrokBundledResources.loadBundledSkills()
    #expect(skills.count >= 2)
    #expect(skills.contains { $0.name == "Research & Summarize" })
    #expect(skills.contains { $0.name == "Code Review Swarm" })
  }
}
