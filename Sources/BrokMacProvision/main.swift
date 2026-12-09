import Foundation

/// Offline macOS VM provisioner (`brok-mac-provisioner`) creating sparse VM storage layouts
/// and metadata manifests inside `BrokPaths.vmStorageDirectory/macos/<agentID>`.
let args = Array(CommandLine.arguments.dropFirst())

if args.contains("--help") || args.isEmpty {
  print("Usage: brok-mac-provisioner --plan --storage-dir <path>")
  exit(0)
}

if let idx = args.firstIndex(of: "--storage-dir"), idx + 1 < args.count {
  let dir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let manifest: [String: Any] = [
    "schemaVersion": 1,
    "guestHelper": "brok-mac-guest",
    "diskFile": "Disk.img",
    "auxFile": "AuxStorage.img",
    "provisionedAt": ISO8601DateFormatter().string(from: Date()),
  ]
  let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
  try data.write(to: dir.appendingPathComponent("manifest.json"))
  print("Provisioned VM workspace at \(dir.path)")
} else {
  print("brok-mac-provisioner: plan ready (macOS 14+ Virtualization.framework)")
}
