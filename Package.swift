// swift-tools-version: 6.0
import PackageDescription

/// Targets forked from Serein (the app shell, its core and its harness runner) keep Swift 5
/// language mode until their strict-concurrency migration; Brok's own targets use Swift 6.
let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
  name: "BrokBot",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "BrokCore", targets: ["BrokCore"]),
    .library(name: "BrokEngines", targets: ["BrokEngines"]),
    .library(name: "BrokProviders", targets: ["BrokProviders"]),
    // A run from a build folder is named after this file in the menu bar and the Dock.
    .executable(name: "Brok Bot", targets: ["BrokMac"]),
    .executable(name: "brok-browser-mcp", targets: ["BrokBrowserMCP"]),
    .executable(name: "brok-process-host", targets: ["BrokProcessHost"]),
    .executable(name: "brok-agent", targets: ["BrokAgent"]),
    .executable(name: "brok-mac-guest", targets: ["BrokMacGuest"]),
    .executable(name: "brok-mac-provisioner", targets: ["BrokMacProvision"]),
  ],
  dependencies: [
    // Release builds update from the newest Brok Bot GitHub release (scripts/build.sh sets SUFeedURL).
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
  ],
  targets: [
    // Brok's own domain layer: memory curator, turn fencing, usage ledger, trust gate, cloud seams.
    .target(
      name: "BrokCore",
      linkerSettings: [
        .linkedLibrary("sqlite3"),
      ]
    ),
    // Brok's BYOK wires (OpenAI Chat/Responses, native Anthropic Messages) and ACP drivers.
    .target(
      name: "BrokEngines",
      dependencies: ["BrokCore"]
    ),
    // Local Seam 2 providers (WebKit browser, VMs, host computer, native Mac connectors, voice).
    .target(
      name: "BrokProviders",
      dependencies: ["BrokCore", "BrokEngines"],
      resources: [
        .copy("Resources"),
      ]
    ),
    // Low-level, domain-neutral support utilities (HTTP, TLS, HTML, file I/O, keys, passwords, UI helpers).
    .target(
      name: "BrokKitSupport",
      swiftSettings: swift5
    ),
    // The app's shell core (forked from SereinCore), organized by domain and re-exporting BrokKitSupport.
    .target(
      name: "BrokKit",
      dependencies: ["BrokCore", "BrokKitSupport"],
      swiftSettings: swift5
    ),
    // Bounded exhaustive model checkers over BrokKit's state machines (--verify-formal).
    .target(
      name: "BrokKitFormal",
      dependencies: ["BrokKit"],
      swiftSettings: swift5
    ),
    // Runs agent turns: the Engines actor, ACP sessions, direct BYOK sessions (forked from SereinEngines).
    .target(
      name: "BrokHarness",
      dependencies: ["BrokKit", "BrokCore", "BrokEngines"],
      swiftSettings: swift5
    ),
    // transcribe.cpp 0.4.2 runs the on-device dictation model on Metal.
    .binaryTarget(
      name: "CTranscribe",
      url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.4.2/TranscribeCpp.xcframework.zip",
      checksum: "650a42ee7836558d3047f328078be2b8a8d4c6e9f6a0a3f4ea145481ad1c1a86"
    ),
    .executableTarget(
      name: "BrokMac",
      dependencies: [
        "BrokKit", "BrokKitFormal", "BrokHarness", "CTranscribe",
        .product(name: "Sparkle", package: "Sparkle"),
      ],
      resources: [
        .copy("PageKit.js"), .copy("PageNav.js"), .copy("KeptPassages.js"), .copy("DarkPages.js"),
        .copy("PasswordCapture.js"), .copy("PagePoint.js"), .copy("PiBrowser.js"), .copy("ClaudeModels.json"),
        .copy("Fonts"), .copy("Icons"), .copy("Mascot"), .copy("Quirks"), .copy("Wallpapers"), .copy("Skills"),
        .copy("Computer"), .copy("Catalog"),
      ],
      swiftSettings: swift5,
      // The app's name and identity for a run from a build folder (scripts/BrokMac-Info.plist).
      linkerSettings: [
        .unsafeFlags([
          "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
          "-Xlinker", Context.packageDirectory + "/scripts/BrokMac-Info.plist",
        ]),
      ]
    ),
    .executableTarget(name: "BrokBrowserMCP", dependencies: ["BrokKit"], swiftSettings: swift5),
    .executableTarget(name: "BrokProcessHost", swiftSettings: swift5),
    .executableTarget(name: "BrokAgent", dependencies: ["BrokKit"], swiftSettings: swift5),
    .executableTarget(name: "BrokMacGuest", dependencies: ["BrokKit"], swiftSettings: swift5),
    .executableTarget(name: "BrokMacProvision", swiftSettings: swift5),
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
      dependencies: ["BrokCore", "BrokEngines", "BrokProviders"]
    ),
    // Brok Native wiring in the forked harness: engine set, Anthropic stream, Smart Trust default.
    .testTarget(
      name: "BrokHarnessTests",
      dependencies: ["BrokHarness", "BrokKit", "BrokCore", "BrokEngines"],
      swiftSettings: swift5
    ),
  ]
)
