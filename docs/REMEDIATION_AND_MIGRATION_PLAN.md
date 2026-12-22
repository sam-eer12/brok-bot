# Brok Bot Remediation, Migration & Verification Plan

This document outlines the engineering changes required across `/Users/sameergupta/Downloads/GitHub/brok-bot` for six workstreams:

1. Keychain vault restart persistence bug
2. Brok Providers & model integration completion
3. Swift 5 to Swift 6 strict concurrency migration
4. Modularizing oversized files in `Sources/BrokMac`
5. Hardening background side-seat reply delivery ("Working on it" hang)
6. Automated and manual verification of the 15-minute TTL task checkpoint cache

Coordinate vault and provider changes with [CP3 for tools and private data](SECURITY_PERFORMANCE_MESSAGES_PLAN.md#phase-3-tools-browser-and-private-data) and [CP5 for streaming](SECURITY_PERFORMANCE_MESSAGES_PLAN.md#phase-5-streaming-and-rendering). The [supplied report](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md) lists the original findings and Messages proposal.

---

## 1. Fix the Keychain Vault Bug (Blank Array After Restart)

### Root Cause
In `Sources/BrokCore/TrustAndVault/SecretVault.swift`, `KeychainSecretVault` maintains `private var knownAccounts: Set<String> = []` strictly in memory. On every app launch/restart, `knownAccounts` starts empty, so `allSecretValues()` iterates over an empty set and returns `[]` until `setSecret(_:forAccount:)` or `getSecret(forAccount:)` is called again for each account.

### Required Changes
- **`Sources/BrokCore/TrustAndVault/SecretVault.swift`**
  - Add a Keychain attribute enumeration helper using `SecItemCopyMatching` with:
    - `kSecClass: kSecClassGenericPassword`
    - `kSecAttrService: service`
    - `kSecReturnAttributes: true`
    - `kSecMatchLimit: kSecMatchLimitAll`
    (matching the existing pattern in `Sources/BrokMac/KeychainItem.swift`'s `accounts(service:)`).
  - Update `allSecretValues()` to query all stored `kSecAttrAccount` names under `service`, merge them into `knownAccounts` (pruning any account returning `errSecItemNotFound`), and return all non-empty secret values.
  - Switch `kSecAttrAccessibleAfterFirstUnlock` to `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` to align with the device-only Keychain policy in `KeychainItem.swift`.
- **`Tests/BrokCoreTests/TrustVaultAndConnectorsTests.swift`**
  - Add a restart-simulation test: store secrets with one `KeychainSecretVault(service:)` instance, instantiate a fresh `KeychainSecretVault(service:)` with the same service name, and assert `allSecretValues()` returns all stored secrets without calling `getSecret(forAccount:)` first.

---

## 2. Complete Brok Providers & Model Integration

### Current Gap
- `BrokCore`, `BrokEngines`, and `BrokProviders` already define the Swift 6 provider architecture (`ProviderWire` including `.openaiResponses`, `BrokDirectEngine`, `OpenAIWire`, `AnthropicWire`, `LocalWebKitBrowserProvider`, `HostMacComputerProvider`, `LocalDockerComputerProvider`, `NativeMacConnectors`).
- `BrokMac` still uses a separate provider table in `BrokKit`, routes direct HTTP turns through `BrokHarness/DirectHTTP`, and does not link `BrokProviders` in `Package.swift`.

### Required Changes
- **`Sources/BrokCore/ModelsAndUsage/ProviderTable.swift` & `Sources/BrokKit/Harness/ProviderTable.swift`**
  - Unify the provider registry so `BrokKit` reuses `BrokCore.ProviderTable` instead of maintaining a parallel provider list, exposing `.openaiResponses` alongside `.openaiChat` and `.anthropicMessages`.
- **`Sources/BrokMac/ProviderStore.swift` & `Sources/BrokMac/DirectProviderSettings.swift`**
  - Support `.openaiResponses` in `ProviderStore.nativeConnection(forModel:in:)` and `ProviderStore.run(_:model:)` (currently `nativeConnection` checks only `.openai` and `.anthropic`).
  - Ensure `connect(...)` and `refreshModels(...)` cleanly handle providers with `lists == false` or manual deployment/model IDs, and pass `ModelFacts` (context window, vision, reasoning, pricing) into `DirectHTTPRoute`.
- **`Sources/BrokHarness/DirectHTTP/DirectHTTPSession.swift`, `AnthropicDirectSession.swift`, & `Sources/BrokEngines/DirectBYOK/BrokDirectEngine.swift`**
  - Consolidate direct BYOK streaming, tool-call dispatch, and reasoning-token extraction onto `BrokEngines` (`BrokDirectEngine`, `OpenAIWire`, `AnthropicWire`) so all 50+ BYOK and local providers share one tested wire implementation.
- **`Package.swift`, `Sources/BrokMac/Browser.swift`, & `Sources/BrokMac/ComputerHost.swift`**
  - Add `"BrokProviders"` to `BrokMac`'s target dependencies in `Package.swift`.
  - Wire `LocalWebKitBrowserProvider`, `HostMacComputerProvider`, `LocalDockerComputerProvider`, and `NativeMacConnectors` into the app runtime where duplicated local implementations or stubs remain.

---

## 3. Migrate Swift 5 Targets to Swift 6 Strict Concurrency

### Current State (`Package.swift`)
- **Already Swift 6:** `BrokCore`, `BrokEngines`, `BrokProviders`, `BrokCoreTests`, `BrokEnginesTests`, `BrokIntegrationTests`.
- **Still Swift 5 (`swiftSettings: swift5`):**
  - Libraries: `BrokKitSupport`, `BrokKit`, `BrokKitFormal`, `BrokHarness`
  - Executables: `BrokMac`, `BrokBrowserMCP`, `BrokProcessHost`, `BrokAgent`, `BrokMacGuest`, `BrokMacProvision`
  - Tests: `BrokHarnessTests`

### Bottom-Up Migration Order
1. **`Package.swift`**: Remove `swiftSettings: swift5` one target at a time in dependency order:
   `BrokKitSupport` -> `BrokKit` -> `BrokKitFormal` -> `BrokHarness` -> helper executables (`BrokProcessHost`, `BrokMacProvision`, `BrokBrowserMCP`, `BrokAgent`, `BrokMacGuest`) -> `BrokMac` -> `BrokHarnessTests`.
2. **`Sources/BrokKitSupport/` & `Sources/BrokKit/`**:
   - Add `Sendable` conformances to pure structs and enums.
   - Replace mutable `static var` globals with `actor`s or `OSAllocatedUnfairLock` / `NSLock`-guarded storage (following `TaskCheckpointCache`).
3. **`Sources/BrokHarness/`**:
   - Make `TurnRequest`, `TurnPrompt`, `DirectHTTPRoute`, and stream event payloads strictly `Sendable`, and annotate cross-actor closures `@Sendable`.
4. **`Sources/BrokMac/`**:
   - Audit `@MainActor` isolation across `ObservableObject` models (`AgentModel`, `AgentHub`, `ProviderStore`, `RelayOrchestrator`, `BrowserModel`).
   - Fix `Task.detached`, `NotificationCenter`, and `DispatchQueue.main` captures, and replace `@unchecked Sendable` wrappers where compiler-checked `Sendable` or actor isolation applies.
5. **`Package.swift` cleanup**: Delete `let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]` once all targets pass `swift build && swift test`.

---

## 4. Modularize Very Large Files in `Sources/BrokMac`

`Sources/BrokMac` currently totals 188,792 lines. Splitting the largest multi-responsibility files into focused extensions/types will improve build times, readability, and Swift 6 concurrency auditing:

| File | Lines | Recommended Split |
| --- | ---: | --- |
| `Sources/BrokMac/RelayOrchestrator.swift` | 6,237 | `RelayOrchestrator+Lifecycle.swift`, `+Approvals.swift`, `+Delivery.swift`, `+Recovery.swift` |
| `Sources/BrokMac/RelayPanel.swift` | 4,444 | `RelayPanel+Timeline.swift`, `+Composer.swift`, `+Cards.swift`, `+StatusStrip.swift` |
| `Sources/BrokMac/ComputerHost.swift` | 2,850 | `ComputerHost+VM.swift`, `+Jobs.swift`, `+Permissions.swift` |
| `Sources/BrokMac/Browser.swift` | 2,664 | `Browser+Tabs.swift`, `+Tasks.swift`, `+Security.swift` |
| `Sources/BrokMac/Agent.swift` | 2,416 | `AgentModels.swift` (`AgentMessage`, `Provider`, `TaskMode`, `Conversation`), `Agent+Send.swift`, `+Routing.swift`, `+Dispatch.swift`, `+Persistence.swift` |
| `Sources/BrokMac/RelayChecks.swift` | 2,071 | Split by domain and migrate pure unit checks into `Tests/BrokHarnessTests/` |
| `Sources/BrokMac/RelayToolHost.swift` | 2,050 | Split by tool namespace (`+Browser.swift`, `+Mac.swift`, `+Team.swift`, `+Secrets.swift`, `+Apps.swift`) |
| `Sources/BrokMac/AgentHub.swift` | 1,315 | Extract `RunGrants`, `RunSpec`, and `AgentRun` into `AgentRun.swift`, keeping `AgentHub.swift` for scheduling and watchdogs |

---

## 5. Resolve & Harden the Background Side-Seat No-Reply Bug

### Already Implemented
- **`Sources/BrokHarness/DirectHTTP/DirectHTTPSession.swift` & `AnthropicDirectSession.swift`**: Forwarded `prompt.packet` and `prompt.registry` into user message text so background side seats on direct providers receive their hand-off context.
- **`Sources/BrokMac/RelayTeams.swift` & `Sources/BrokMac/Agent.swift`**: Added `keepNativeTools` on `AgentModel.DispatchTarget` (enabled when `record.side == .background`) so background side seats retain `NativeConnections` and Mail/Messages helper flags.
- **`Sources/BrokMac/RelayPanel.swift` & `Sources/BrokMac/ChatParts.swift`**: Added live elapsed time (`since: helper.startedAt`) and a Stop button (`relay.stopSeats(askedIn:to:)`) to `TypingRow`.

### Remaining Edge Cases to Harden
- **`Sources/BrokMac/RelayTeams.swift`** (`postReport` / handoff completion):
  - Ensure that if a background side seat ends with empty final `text` (for example, output landed only in `run.commentary`, the turn ended after tool calls without a final assistant message, or it failed silently), it still closes the handoff record and posts a fallback summary or error into the parent chat so `busyHelpers` never stays stuck showing `Working on it`.
- **`Sources/BrokMac/AgentHub.swift`** (`check()` watchdog):
  - Verify `.handoff` / `.background` runs enforce bounded idle and hard timeouts so a hung direct HTTP stream transitions the handoff record to `.failed` and clears the typing row.

---

## 6. Verify the 15-Minute TTL Task Checkpoint Cache

### Implemented Files
- `Sources/BrokKit/Runs/TaskCheckpointCache.swift` (15-minute TTL, atomic persistence to `relay/task-checkpoints.json`, `NSLock`-synchronized)
- `Sources/BrokMac/AgentHub.swift` (`checkpoints` store, `saveCheckpoint(for:failure:)`, clear on `.done`, save on `.stuck`/`.stopped`)
- `Sources/BrokMac/EngineTurn.swift` (save + inject checkpoint on `.tell`, `.freshSession`, `.retry` without nesting duplicates)
- `Sources/BrokMac/Agent.swift` (inject checkpoint on cold/direct/recovery turns, clear on `deleteThread`, preserve across `rewind`)
- `Sources/BrokMac/RelaySideSeats.swift` (save + seed checkpoint from parent chat to background side seat in `moveLongTurn`)

### Automated Tests to Add (`Tests/BrokHarnessTests/TaskCheckpointCacheTests.swift`)
- [ ] **Restart persistence**: Record a checkpoint to a temp `relay/task-checkpoints.json`, open a new `TaskCheckpointCache(file:)`, and assert `active(for:)` and `resumeBlock(for:)` return the saved steps, partial output, and failure reason.
- [ ] **15-minute TTL boundary**: Assert `active(for:now:)` returns the checkpoint at `t + 14m59s` and returns `nil` (and evicts it from disk) at `t + 15m01s`.
- [ ] **Background handoff seeding**: Assert `seed(from: parentID, to: seatID)` copies the checkpoint to the side-seat thread without mutating or clearing the parent's entry.
- [ ] **Lifecycle invariants**: Verify `.done` and `deleteThread` clear the checkpoint, `.stuck`/`.stopped` save it, and `AgentModel.rewind` preserves it so **Try again** resumes instead of restarting.
- [ ] **No duplicate block nesting**: Assert repeated `.tell` / `.freshSession` / `.retry` recoveries in `EngineTurn` build from the original `request.prompt.message`.

### Local Manual Verification (Run Outside Sandbox)
1. Run `swift build && swift test` in Terminal or Xcode to verify full compilation and test execution.
2. Launch Brok Bot and trigger a multi-step task (e.g., drafting/sending emails to multiple contacts).
3. Stop or fail the run mid-way (or allow it to move to a background side seat) and verify `relay/task-checkpoints.json` in Brok's Library folder records the completed steps and partial output.
4. Click **Try again** (or let the background seat run) and confirm the agent resumes from the remaining items without repeating completed work, and clears the checkpoint entry once the task finishes `.done`.
