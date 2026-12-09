import Foundation

public enum ComputerPlace: String, Sendable, Codable, CaseIterable, Equatable {
  case builtInLinuxVM
  case macOSVM
  case docker
  case hostMac
  case e2b
  case daytona
  case sshRemote

  public var isCloudHosted: Bool {
    switch self {
    case .e2b, .daytona, .sshRemote: return true
    case .builtInLinuxVM, .macOSVM, .docker, .hostMac: return false
    }
  }
}

public struct ComputerCapabilities: Sendable, Codable, Equatable {
  public var supportsShell: Bool
  public var supportsGUI: Bool
  public var supportsSnapshots: Bool
  public var networkMediated: Bool

  public init(
    supportsShell: Bool = true,
    supportsGUI: Bool = false,
    supportsSnapshots: Bool = true,
    networkMediated: Bool = true
  ) {
    self.supportsShell = supportsShell
    self.supportsGUI = supportsGUI
    self.supportsSnapshots = supportsSnapshots
    self.networkMediated = networkMediated
  }
}

public struct ComputerHandle: Sendable, Codable, Equatable, Hashable {
  public var handleID: String
  public var agentID: String
  public var place: ComputerPlace

  public init(handleID: String, agentID: String, place: ComputerPlace) {
    self.handleID = handleID
    self.agentID = agentID
    self.place = place
  }
}

public struct SandboxedCommand: Sendable, Codable, Equatable {
  public var executable: String
  public var arguments: [String]
  public var workingDirectory: String?
  public var timeoutSeconds: Int

  public init(
    executable: String,
    arguments: [String] = [],
    workingDirectory: String? = nil,
    timeoutSeconds: Int = 60
  ) {
    self.executable = executable
    self.arguments = arguments
    self.workingDirectory = workingDirectory
    self.timeoutSeconds = timeoutSeconds
  }
}

/// SEAM 2B: Decouples Computer execution from local Apple Virtualization VM / Mac Host vs. Cloud VMs.
public protocol ComputerProviderPort: Sendable {
  var place: ComputerPlace { get }
  var capabilities: ComputerCapabilities { get }
  func ensureStarted(for agentID: String) async throws -> ComputerHandle
  func runCommand(_ command: SandboxedCommand, on handle: ComputerHandle) async throws -> UntrustedToolOutput
  func pause(_ handle: ComputerHandle) async throws
  func resetToCheckpoint(_ handle: ComputerHandle) async throws
}
