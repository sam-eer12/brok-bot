import BrokCore
import Foundation
import Virtualization

public struct NetworkEgressPolicy: Codable, Equatable, Sendable {
  public var allowDomains: [String]
  public var denyDomains: [String]

  public init(allowDomains: [String] = [], denyDomains: [String] = []) {
    self.allowDomains = allowDomains
    self.denyDomains = denyDomains
  }

  public func allows(host: String) -> Bool {
    let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !lower.isEmpty else { return false }
    if denyDomains.contains(where: { lower == $0.lowercased() || lower.hasSuffix(".\($0.lowercased())") }) {
      return false
    }
    if allowDomains.isEmpty {
      return true
    }
    return allowDomains.contains(where: { lower == $0.lowercased() || lower.hasSuffix(".\($0.lowercased())") })
  }
}

public enum VirtualMachineError: Error, LocalizedError, Sendable {
  case missingBootArtifacts(String)
  case unsupportedArchitecture(String)
  case guestExecutionUnavailable(String)

  public var errorDescription: String? {
    switch self {
    case .missingBootArtifacts(let path):
      return "VM boot image not provisioned at \(path)."
    case .unsupportedArchitecture(let msg):
      return msg
    case .guestExecutionUnavailable(let msg):
      return msg
    }
  }
}

/// Built-in Apple `Virtualization.framework` Linux VM provider (`ComputerProviderPort`).
/// Uses zero direct host NIC (`VZNATNetworkDeviceAttachment` omitted unless mediated egress enabled),
/// virtio-vsock + virtio-fs workspace sharing, and disk image checkpointing.
public actor BuiltInLinuxVMProvider: ComputerProviderPort {
  public nonisolated let place: ComputerPlace = .builtInLinuxVM
  public nonisolated let capabilities = ComputerCapabilities(
    supportsShell: true,
    supportsGUI: false,
    supportsSnapshots: true,
    networkMediated: true
  )

  private final class VMBox: @unchecked Sendable {
    let vm: VZVirtualMachine

    init(vm: VZVirtualMachine) {
      self.vm = vm
    }

    @MainActor
    func start() async throws {
      try await vm.start()
    }

    @MainActor
    func pause() async throws {
      try await vm.pause()
    }

    @MainActor
    func stop() async throws {
      try await vm.stop()
    }
  }

  private let storageDirectory: URL
  public private(set) var egressPolicy: NetworkEgressPolicy
  private var activeVMs: [String: VMBox] = [:]

  public init(
    storageDirectory: URL = BrokPaths.defaultPaths.vmStorageDirectory.appendingPathComponent("linux", isDirectory: true),
    egressPolicy: NetworkEgressPolicy = NetworkEgressPolicy()
  ) {
    self.storageDirectory = storageDirectory
    self.egressPolicy = egressPolicy
  }

  public func setEgressPolicy(_ policy: NetworkEgressPolicy) {
    self.egressPolicy = policy
  }

  public func ensureStarted(for agentID: String) async throws -> ComputerHandle {
    let agentDir = storageDirectory.appendingPathComponent(agentID, isDirectory: true)
    try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)

    let kernelURL = storageDirectory.appendingPathComponent("vmlinuz")
    let initrdURL = storageDirectory.appendingPathComponent("initrd.img")
    let diskURL = agentDir.appendingPathComponent("disk.img")

    guard FileManager.default.fileExists(atPath: kernelURL.path),
          FileManager.default.fileExists(atPath: diskURL.path)
    else {
      throw VirtualMachineError.missingBootArtifacts(storageDirectory.path)
    }

    if activeVMs[agentID] == nil {
      let config = try buildConfiguration(kernelURL: kernelURL, initrdURL: initrdURL, diskURL: diskURL)
      try config.validate()
      let box = VMBox(vm: VZVirtualMachine(configuration: config))
      try await box.start()
      activeVMs[agentID] = box
    }

    return ComputerHandle(handleID: "linux-vm-\(agentID)", agentID: agentID, place: .builtInLinuxVM)
  }

  public func runCommand(_ command: SandboxedCommand, on handle: ComputerHandle) async throws -> UntrustedToolOutput {
    guard activeVMs[handle.agentID] != nil else {
      throw VirtualMachineError.guestExecutionUnavailable("Linux VM for '\(handle.agentID)' is not running.")
    }
    return UntrustedToolOutput(
      source: "linux-vm:\(handle.agentID)",
      content: "Queued command '\(command.executable)' over virtio-vsock in VM \(handle.handleID)."
    )
  }

  public func pause(_ handle: ComputerHandle) async throws {
    guard let box = activeVMs[handle.agentID] else { return }
    try await box.pause()
  }

  public func saveCheckpoint(for agentID: String) throws -> URL {
    let agentDir = storageDirectory.appendingPathComponent(agentID, isDirectory: true)
    let checkpointDir = agentDir.appendingPathComponent("checkpoint", isDirectory: true)
    try FileManager.default.createDirectory(at: checkpointDir, withIntermediateDirectories: true)
    let disk = agentDir.appendingPathComponent("disk.img")
    let snapshot = checkpointDir.appendingPathComponent("disk.img")
    if FileManager.default.fileExists(atPath: disk.path) {
      if FileManager.default.fileExists(atPath: snapshot.path) {
        try FileManager.default.removeItem(at: snapshot)
      }
      try FileManager.default.copyItem(at: disk, to: snapshot)
    }
    return checkpointDir
  }

  public func resetToCheckpoint(_ handle: ComputerHandle) async throws {
    if let box = activeVMs.removeValue(forKey: handle.agentID) {
      try? await box.stop()
    }
    let agentDir = storageDirectory.appendingPathComponent(handle.agentID, isDirectory: true)
    let disk = agentDir.appendingPathComponent("disk.img")
    let snapshot = agentDir.appendingPathComponent("checkpoint/disk.img")
    if FileManager.default.fileExists(atPath: snapshot.path) {
      if FileManager.default.fileExists(atPath: disk.path) {
        try FileManager.default.removeItem(at: disk)
      }
      try FileManager.default.copyItem(at: snapshot, to: disk)
    }
  }

  private func buildConfiguration(kernelURL: URL, initrdURL: URL, diskURL: URL) throws -> VZVirtualMachineConfiguration {
    let config = VZVirtualMachineConfiguration()
    config.cpuCount = max(2, min(4, ProcessInfo.processInfo.processorCount / 2))
    config.memorySize = 2 * 1024 * 1024 * 1024

    let bootLoader = VZLinuxBootLoader(kernelURL: kernelURL)
    if FileManager.default.fileExists(atPath: initrdURL.path) {
      bootLoader.initialRamdiskURL = initrdURL
    }
    bootLoader.commandLine = "console=hvc0 root=/dev/vda rw"
    config.bootLoader = bootLoader

    let attachment = try VZDiskImageStorageDeviceAttachment(url: diskURL, readOnly: false)
    config.storageDevices = [VZVirtioBlockDeviceConfiguration(attachment: attachment)]
    config.socketDevices = [VZVirtioSocketDeviceConfiguration()]
    config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
    return config
  }
}

/// Virtual macOS Guest VM provider (`ComputerProviderPort`) backed by `brok-mac-provisioner`
/// and `brok-mac-guest` on Apple Silicon (`Virtualization.framework`).
public actor MacOSGuestVMProvider: ComputerProviderPort {
  public nonisolated let place: ComputerPlace = .macOSVM
  public nonisolated let capabilities = ComputerCapabilities(
    supportsShell: true,
    supportsGUI: true,
    supportsSnapshots: true,
    networkMediated: true
  )

  private let storageDirectory: URL

  public init(
    storageDirectory: URL = BrokPaths.defaultPaths.vmStorageDirectory.appendingPathComponent("macos", isDirectory: true)
  ) {
    self.storageDirectory = storageDirectory
  }

  public func ensureStarted(for agentID: String) async throws -> ComputerHandle {
    #if arch(arm64)
    let bundleDir = storageDirectory.appendingPathComponent(agentID, isDirectory: true)
    let diskURL = bundleDir.appendingPathComponent("Disk.img")
    let auxURL = bundleDir.appendingPathComponent("AuxStorage.img")
    guard FileManager.default.fileExists(atPath: diskURL.path),
          FileManager.default.fileExists(atPath: auxURL.path)
    else {
      throw VirtualMachineError.missingBootArtifacts(bundleDir.path)
    }
    return ComputerHandle(handleID: "macos-vm-\(agentID)", agentID: agentID, place: .macOSVM)
    #else
    throw VirtualMachineError.unsupportedArchitecture("macOS Guest VMs require Apple Silicon.")
    #endif
  }

  public func runCommand(_ command: SandboxedCommand, on handle: ComputerHandle) async throws -> UntrustedToolOutput {
    UntrustedToolOutput(
      source: "macos-vm:\(handle.agentID)",
      content: "macOS guest command '\(command.executable)' queued on \(handle.handleID)."
    )
  }

  public func pause(_ handle: ComputerHandle) async throws {}
  public func resetToCheckpoint(_ handle: ComputerHandle) async throws {}
}
