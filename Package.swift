// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "BrokBot",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "BrokCore", targets: ["BrokCore"]),
    .library(name: "BrokEngines", targets: ["BrokEngines"]),
    .library(name: "BrokUI", targets: ["BrokUI"]),
    .executable(name: "Brok", targets: ["BrokMac"]),
    .executable(name: "brok-browser-mcp", targets: ["BrokBrowserMCP"]),
    .executable(name: "brok-process-host", targets: ["BrokProcessHost"]),
    .executable(name: "brok-mac-guest", targets: ["BrokMacGuest"]),
    .executable(name: "brok-mac-provisioner", targets: ["BrokMacProvision"]),
  ],
  targets: [
    .target(
      name: "BrokCore",
      linkerSettings: [
        .linkedLibrary("sqlite3"),
      ]
    ),
    .target(
      name: "BrokEngines",
      dependencies: ["BrokCore"]
    ),
    .target(
      name: "BrokUI",
      dependencies: ["BrokCore", "BrokEngines"],
      resources: [
        .copy("Resources"),
      ]
    ),
    .executableTarget(
      name: "BrokMac",
      dependencies: ["BrokUI", "BrokCore", "BrokEngines"]
    ),
    .executableTarget(
      name: "BrokBrowserMCP",
      dependencies: ["BrokCore"]
    ),
    .executableTarget(
      name: "BrokProcessHost"
    ),
    .executableTarget(
      name: "BrokMacGuest",
      dependencies: ["BrokCore"]
    ),
    .executableTarget(
      name: "BrokMacProvision"
    ),
    .testTarget(
      name: "BrokCoreTests",
      dependencies: ["BrokCore"]
    ),
    .testTarget(
      name: "BrokEnginesTests",
      dependencies: ["BrokCore", "BrokEngines"]
    ),
    .testTarget(
      name: "BrokIntegrationTests",
      dependencies: ["BrokCore", "BrokEngines", "BrokUI"]
    ),
  ]
)
