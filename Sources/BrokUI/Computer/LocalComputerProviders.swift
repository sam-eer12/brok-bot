import BrokCore
import Foundation

public enum LocalComputerError: Error, LocalizedError, Sendable, Equatable {
  case workingDirectoryNotGranted(String)
  case executableNotFound(String)
  case timedOut(seconds: Int)

  public var errorDescription: String? {
    switch self {
    case .workingDirectoryNotGranted(let path):
      return "Directory '\(path)' is outside granted host workspace folders."
    case .executableNotFound(let path):
      return "Executable not found: \(path)"
    case .timedOut(let seconds):
      return "Sandboxed command timed out after \(seconds)s."
    }
  }
}

/// Host Mac command provider strictly confined to user-granted workspace roots.
public actor HostMacComputerProvider: ComputerProviderPort {
  public nonisolated let place: ComputerPlace = .hostMac
  public nonisolated let capabilities = ComputerCapabilities(
    supportsShell: true,
    supportsGUI: true,
    supportsSnapshots: false,
    networkMediated: false
  )

  private var grantedRoots: [URL]

  public init(grantedRoots: [URL] = []) {
    self.grantedRoots = grantedRoots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
  }

  public func grantFolder(_ url: URL) {
    let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
    if !grantedRoots.contains(normalized) {
      grantedRoots.append(normalized)
    }
  }

  public func ensureStarted(for agentID: String) async throws -> ComputerHandle {
    ComputerHandle(handleID: "host-\(agentID)", agentID: agentID, place: .hostMac)
  }

  public func runCommand(
    _ command: SandboxedCommand,
    on handle: ComputerHandle
  ) async throws -> UntrustedToolOutput {
    let targetDir = try validateWorkingDirectory(command.workingDirectory)
    return try await Self.executeProcess(
      executablePath: command.executable,
      arguments: command.arguments,
      workingDirectory: targetDir,
      timeoutSeconds: command.timeoutSeconds,
      source: "host-mac"
    )
  }

  public func pause(_ handle: ComputerHandle) async throws {}
  public func resetToCheckpoint(_ handle: ComputerHandle) async throws {}

  public func validateWorkingDirectory(_ rawPath: String?) throws -> URL {
    guard !grantedRoots.isEmpty else {
      throw LocalComputerError.workingDirectoryNotGranted(rawPath ?? "<none>")
    }
    let candidate: URL
    if let rawPath, !rawPath.isEmpty {
      candidate = URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath()
    } else {
      candidate = grantedRoots[0]
    }
    let allowed = grantedRoots.contains { root in
      candidate.path == root.path || candidate.path.hasPrefix(root.path + "/")
    }
    guard allowed else {
      throw LocalComputerError.workingDirectoryNotGranted(candidate.path)
    }
    return candidate
  }

  fileprivate static func executeProcess(
    executablePath: String,
    arguments: [String],
    workingDirectory: URL?,
    timeoutSeconds: Int,
    source: String
  ) async throws -> UntrustedToolOutput {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executablePath)
    proc.arguments = arguments
    proc.currentDirectoryURL = workingDirectory
    let stdout = Pipe()
    let stderr = Pipe()
    proc.standardOutput = stdout
    proc.standardError = stderr

    try proc.run()
    let deadline = Date().addingTimeInterval(TimeInterval(max(1, timeoutSeconds)))
    while proc.isRunning && Date() < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    if proc.isRunning {
      proc.terminate()
      throw LocalComputerError.timedOut(seconds: timeoutSeconds)
    }

    let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let combined = [
      "exitCode=\(proc.terminationStatus)",
      out.isEmpty ? nil : out,
      err.isEmpty ? nil : "[stderr]\n\(err)",
    ].compactMap { $0 }.joined(separator: "\n")

    return UntrustedToolOutput(source: source, content: combined)
  }
}

/// Local Docker container command provider conforming to Seam 2B (`ComputerProviderPort`).
public actor LocalDockerComputerProvider: ComputerProviderPort {
  public nonisolated let place: ComputerPlace = .docker
  public nonisolated let capabilities = ComputerCapabilities(
    supportsShell: true,
    supportsGUI: false,
    supportsSnapshots: true,
    networkMediated: true
  )

  private let dockerPath: String
  private let imageName: String

  public init(dockerPath: String = "/usr/local/bin/docker", imageName: String = "ubuntu:24.04") {
    self.dockerPath = dockerPath
    self.imageName = imageName
  }

  public func isAvailable() -> Bool {
    FileManager.default.isExecutableFile(atPath: dockerPath)
      || FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/docker")
  }

  public func ensureStarted(for agentID: String) async throws -> ComputerHandle {
    ComputerHandle(handleID: "docker-\(agentID)", agentID: agentID, place: .docker)
  }

  public func runCommand(
    _ command: SandboxedCommand,
    on handle: ComputerHandle
  ) async throws -> UntrustedToolOutput {
    let resolvedDocker = FileManager.default.isExecutableFile(atPath: dockerPath)
      ? dockerPath
      : "/opt/homebrew/bin/docker"
    guard FileManager.default.isExecutableFile(atPath: resolvedDocker) else {
      throw LocalComputerError.executableNotFound(resolvedDocker)
    }
    let args = ["run", "--rm", imageName, command.executable] + command.arguments
    return try await HostMacComputerProvider.executeProcess(
      executablePath: resolvedDocker,
      arguments: args,
      workingDirectory: nil,
      timeoutSeconds: command.timeoutSeconds,
      source: "local-docker"
    )
  }

  public func pause(_ handle: ComputerHandle) async throws {}
  public func resetToCheckpoint(_ handle: ComputerHandle) async throws {}
}

/// Capability descriptors for Apple `Virtualization.framework` Linux/macOS VMs
/// and Cloud VMs (E2B, Daytona, SSH Remote).
public struct ComputerEnvironmentDescriptor: Codable, Equatable, Identifiable, Sendable {
  public var id: String { place.rawValue }
  public var place: ComputerPlace
  public var displayName: String
  public var summary: String
  public var capabilities: ComputerCapabilities

  public init(
    place: ComputerPlace,
    displayName: String,
    summary: String,
    capabilities: ComputerCapabilities
  ) {
    self.place = place
    self.displayName = displayName
    self.summary = summary
    self.capabilities = capabilities
  }

  public static let allDescriptors: [ComputerEnvironmentDescriptor] = [
    ComputerEnvironmentDescriptor(
      place: .builtInLinuxVM,
      displayName: "Built-in Linux VM",
      summary: "Apple Virtualization.framework guest with mediated egress and instant snapshots.",
      capabilities: ComputerCapabilities(supportsShell: true, supportsGUI: false, supportsSnapshots: true, networkMediated: true)
    ),
    ComputerEnvironmentDescriptor(
      place: .macOSVM,
      displayName: "macOS Guest VM",
      summary: "Isolated virtual macOS guest via Virtualization.framework.",
      capabilities: ComputerCapabilities(supportsShell: true, supportsGUI: true, supportsSnapshots: true, networkMediated: true)
    ),
    ComputerEnvironmentDescriptor(
      place: .docker,
      displayName: "Docker on Mac",
      summary: "Runs commands inside local ephemeral Docker containers.",
      capabilities: ComputerCapabilities(supportsShell: true, supportsGUI: false, supportsSnapshots: true, networkMediated: true)
    ),
    ComputerEnvironmentDescriptor(
      place: .hostMac,
      displayName: "Host Mac (Granted Folders)",
      summary: "Direct macOS execution confined strictly to owner-granted workspace folders.",
      capabilities: ComputerCapabilities(supportsShell: true, supportsGUI: true, supportsSnapshots: false, networkMediated: false)
    ),
    ComputerEnvironmentDescriptor(
      place: .e2b,
      displayName: "E2B Cloud Sandbox",
      summary: "v2 Cloud Sandbox seam for remote ephemeral Linux sandboxes.",
      capabilities: ComputerCapabilities(supportsShell: true, supportsGUI: false, supportsSnapshots: true, networkMediated: true)
    ),
    ComputerEnvironmentDescriptor(
      place: .daytona,
      displayName: "Daytona Workspace",
      summary: "v2 Cloud Sandbox seam for persistent remote dev environments.",
      capabilities: ComputerCapabilities(supportsShell: true, supportsGUI: false, supportsSnapshots: true, networkMediated: true)
    ),
    ComputerEnvironmentDescriptor(
      place: .sshRemote,
      displayName: "SSH Remote Host",
      summary: "v2 Cloud/Remote seam over authenticated SSH.",
      capabilities: ComputerCapabilities(supportsShell: true, supportsGUI: false, supportsSnapshots: false, networkMediated: false)
    ),
  ]
}
