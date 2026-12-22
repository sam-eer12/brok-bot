# Brok Bot — Security Audit, Performance Audit & macOS Messages Integration Plan

> [!IMPORTANT]
> **Supplied report, pending verification.** Keep this document and its evidence private under the [security policy](../SECURITY.md) until coordinated disclosure. The findings, severities, estimates, line numbers and proposed fixes below come from the supplied audit. They do not represent a fresh audit or completed work.
>
> Use the [phased work plan and checkpoint log](SECURITY_PERFORMANCE_MESSAGES_PLAN.md) to track decisions and results. This Markdown edition replaces local file URLs with repository links, labels the findings for tracking and retains the proposed Messages design, including its example script. Line numbers refer to the supplied snapshot.

> [!NOTE]
> The original read-only audit covered `Sources/` (`BrokCore`, `BrokEngines`, `BrokProviders`, `BrokKitSupport`, `BrokKit`, `BrokHarness`, `BrokMac`, `BrokBrowserMCP`, `BrokProcessHost`, `BrokAgent`, `BrokMacGuest`, `BrokMacProvision`), `scripts/`, `.github/workflows/` and `web/`. No source files were modified and no exploit payloads were included.

## Executive summary

| Area | Critical | High | Medium | Low |
| --- | ---: | ---: | ---: | ---: |
| Security audit | 2 | 19 | 19 | 15+ |
| Performance audit | — | 8 | 12 | 3 |

The report groups some items together. The totals above are the supplied estimates. The tracking IDs below identify those groups.

**Top five priorities before enabling the macOS Messages bridge or shipping another release**

1. **C1** — Default Smart Trust skips approval cards and send caps in [ApprovalDoor.swift](../Sources/BrokKit/Trust/ApprovalDoor.swift#L171-L178).
2. **C2** — The self-updater can skip checksums, omit signature checks, strip quarantine and run a privileged temporary script in [Updates.swift](../Sources/BrokMac/Updates.swift#L419-L427).
3. **H1–H2** — Second-order `{{key}}` template substitution and shell injection in [CapabilityHost.swift](../Sources/BrokMac/CapabilityHost.swift#L240-L256) and [RestSandboxTransport.swift](../Sources/BrokMac/RestSandboxTransport.swift#L107-L123).
4. **H9, H3** — HTML/WebArchive network and local file access plus symlink races in [RelayFileTools.swift](../Sources/BrokMac/RelayFileTools.swift#L169-L207), and connector risk classification in [MCPClient.swift](../Sources/BrokCore/Connectors/MCPClient.swift#L184-L195) and [ComposioClient.swift](../Sources/BrokCore/Connectors/ComposioClient.swift#L71-L74).
5. **P1–P4** — Per-round `URLSession` creation, byte-by-byte reads, quadratic SSE parsing and string appends, and 60–120 Hz `PacedTextModel` reparsing with linear cache eviction.

## Part 1 — Security vulnerability audit

### Critical findings

#### C1. Smart Trust and Allow all return the same decision

**Locations** — [ApprovalDoor.swift](../Sources/BrokKit/Trust/ApprovalDoor.swift#L171-L204) and [ApprovalLevel.swift](../Sources/BrokKit/Trust/ApprovalLevel.swift#L18-L73).

**Affected callers**

- [ConnectionTools.swift](../Sources/BrokMac/ConnectionTools.swift#L184-L214) skips both the approval card and `maxSendsPerTask` when the decision is automatic. Line 194 checks `if decision == .ask`.
- [PageUpload.swift](../Sources/BrokMac/PageUpload.swift#L70-L91) auto-approves uploads despite its documentation and `ApprovalGate.personOnly`.
- [PageToolBridge.swift](../Sources/BrokMac/PageToolBridge.swift#L86-L168), `MacRun.swift:25–31` (with `LocalExecution.newInstallDefault = .always`), `NativeConnectionTools.swift:346–365` (with `isOn()` and `scheduledOn()` defaulting to true), `RelaySecrets.swift:101–103`, `Browser+Tools.swift:223–504` and `MacTasks.swift:13–43`.

**Mechanism** — `ApprovalDoor.answer` checks `boundary(request, facts)`, which omits `ApprovalGate.mustAsk` and `ApprovalGate.personOnly`, then checks only `if request.standing.level == .everyStep`. Under the default `.riskyOnly`, every non-payment, non-`.access` action outside that boundary returns `.run` (`.auto`).

**Impact** — Default installs could send, reply to or delete email and messages without a send cap, upload files, invoke page tools, execute destructive `mac_run` commands, change Calendar, Reminders or Notes and install updates or change settings without asking.

**Proposed fix** — Enforce `mustAsk` and `personOnly` under Smart Trust and preserve the documented person-only floor even under `.proactive`. Enforce `Connections.maxSendsPerTask` independently of the decision. Default `NativeConnection.isOn()` and `scheduledOn()` to false.

#### C2. Self-updater verification and privileged installation

**Locations** — [Updates.swift](../Sources/BrokMac/Updates.swift#L383-L475), [Updates.swift](../Sources/BrokMac/Updates.swift#L575-L654) and [UpdateFeedParser.swift](../Sources/BrokCore/Support/UpdateFeedParser.swift#L198-L292).

1. `resolveExpectedSHA256` swallows fetch failures with `try?` and returns `nil`. The conditional at line 420 then skips checksum verification.
2. `extractAndValidateApp` checks only `CFBundleIdentifier == "com.brokbot.mac"` and executable existence. It lacks a `SecStaticCodeCheckValidity`, Team ID, Developer ID or Sparkle EdDSA check, then removes `com.apple.quarantine` using `xattr`.
3. For a non-writable `/Applications`, `performStagedInstall` writes `install-update.sh` to a user-writable temporary directory without `0700` permissions and runs it with administrator privileges. The AppleScript invocation lacks an argument terminator. The script polls for up to 30 seconds (150 × 0.2 s) before removing the backup, moving the staged app, removing quarantine, deleting staging and reopening the target as root.
4. `release.assetName` and the `Info.plist` executable name are appended without rejecting separators or parent components. `UpdateFeedParser` falls back to a SHA-256 match in release notes without binding it to the asset name.

**Impact** — Missing or altered checksums could permit unverified installation. Mutable staging paths during privileged work could allow unintended deletion, replacement or execution.

**Proposed fix** — Fail closed unless the expected signing identity verifies through Developer ID and Team ID via `SecStaticCodeCheckValidity` and/or Sparkle EdDSA. Require an asset-specific checksum and remove the release-body fallback. For privileged installs, use an `SMAppService` helper or a root-owned `0700` staging directory with signature re-verification before swapping. Never execute a privileged script from a user-writable temporary directory.

### High findings

#### Trust gate, connectors and secret handling

1. **H1 — Template substitution and shell arguments in CapabilityHost** · [CapabilityHost.swift](../Sources/BrokMac/CapabilityHost.swift#L236-L263) and [CapabilityHost.swift](../Sources/BrokMac/CapabilityHost.swift#L346-L429)
   - Sequential unordered `replacingOccurrences` substitutes model or user arguments before `{{key}}`. A placeholder inside an argument could expand to the raw Keychain value loaded whenever `spec.keychainID` exists. URL variables use `.urlPathAllowed`, which preserves reserved query and path characters. `.shell` embeds raw arguments in a command for `DeviceHost.shared.exec` and skips confirmation for `.read`.
   - Substitute only once over the original template. Use unreserved URL encoding and `JSONSerialization`. Pass shell parameters as argv or validate and escape them strictly. Require approval or an explicit allowlist for shell templates.
2. **H2 — Secondary expansion, command output and URL handling in RestSandboxTransport** · [RestSandboxTransport.swift](../Sources/BrokMac/RestSandboxTransport.swift#L85-L180) and [RestSandboxTransport.swift](../Sources/BrokMac/RestSandboxTransport.swift#L301-L313)
   - Substituting `mergedVariables` before `{{key}}` can expose the API key in remote commands and unredacted `exec` output. `.urlPathAllowed` preserves `/`, `.`, `&`, `=`, `@` and `:`. `jsonEscaped` misses most control characters in `0x00–0x1F`.
   - Use single-pass replacement, strict segment encoding with dot-segment rejection, `JSONSerialization` and `SecretRedactor` for stdout, stderr and errors.
3. **H3 — Substring-based tool risk** · [MCPClient.swift](../Sources/BrokCore/Connectors/MCPClient.swift#L184-L195) and [ComposioClient.swift](../Sources/BrokCore/Connectors/ComposioClient.swift#L71-L74)
   - Read-like substrings (`get_`, `list_`, `read_`, `search_`, `find_`, `fetch_` and broader Composio matches) assign `.readOnly` before destructive verbs are considered.
   - Default third-party tools to `.externalCommit` and destructive actions to `.paymentOrDestructiveHost`. Never lower risk by substring.
4. **H4 — Tool shadowing and unfenced server guides** · [ToolCatalog.swift](../Sources/BrokCore/Connectors/ToolCatalog.swift#L36-L41) and [BrokToolDispatcher.swift](../Sources/BrokEngines/DirectBYOK/BrokToolDispatcher.swift#L166-L181)
   - Connectors can overwrite native names and risk levels. Raw `serverGuide` text sits outside the untrusted-data boundary.
   - Namespace by `serverID`, reject native and existing name collisions and wrap guides with `UntrustedDataFencing.wrap(...)`.
5. **H5 — ACP one-time permission selection** · [ACPSession.swift](../Sources/BrokEngines/ACP/ACPSession.swift#L209-L259)
   - `allow_always` may be selected before `allow_once`. Child-reported read/search kinds receive `.readOnly`, the destructive tier is unused and the session skips `markOutsideActionStarted` and `markUncertainSideEffect`.
   - Select only `allow_once` for a one-time approval, classify requests at least as `.externalCommit` and mark side effects before returning permission.
6. **H6 — HTTPS, network destinations and OAuth binding** · [OAuth21PKCE.swift](../Sources/BrokCore/Connectors/OAuth21PKCE.swift#L110-L338), [MCPClient.swift](../Sources/BrokCore/Connectors/MCPClient.swift#L29-L56), [ComposioClient.swift](../Sources/BrokCore/Connectors/ComposioClient.swift#L27-L94), [AnthropicWire.swift](../Sources/BrokEngines/DirectBYOK/AnthropicWire.swift#L32-L44) and [OpenAIWire.swift](../Sources/BrokEngines/DirectBYOK/OpenAIWire.swift#L107-L119)
   - The report identifies non-loopback HTTP in OAuth, MCP, Composio and custom BYOK endpoints, missing RFC 8414 issuer checks, missing state and redirect binding, and unvalidated tool slugs.
   - Require HTTPS outside loopback. Block link-local, metadata and private destinations absent explicit opt-in. Verify issuer, bind single-use cryptographically random state to the verifier and redirect URI, and validate tool slugs against `^[A-Za-z0-9_-]+$`.

#### Subprocesses, filesystem, IPC and AppleScript

7. **H7 — Native Mail and Messages argument handling** · [NativeMacConnectors.swift](../Sources/BrokProviders/Connectors/NativeMacConnectors.swift#L187-L190)
   - `proc.arguments = ["-e", script] + arguments` allows leading-dash recipients to be parsed as options. The supplied report records a local compiler error `-2752`.
   - Insert `"--"` before arguments and strictly validate emails and phone numbers in line with `Connections.handle`.
8. **H8 — Browser IPC and read-only evaluation** · [BrowserIPC.swift](../Sources/BrokCore/Connectors/BrowserIPC.swift#L55-L116) and [LocalWebKitBrowserProvider.swift](../Sources/BrokProviders/Browser/LocalWebKitBrowserProvider.swift#L111-L193)
   - The socket lacks peer authentication, sets `0600` after binding and bypasses `ApprovalGate` and `TurnFenceStore`. `.evaluateReadOnly` accepts arbitrary JavaScript.
   - Verify peer UID and a random bearer token, require a non-symlink `0700` parent directory before binding, enforce approval and fencing, and restrict evaluation to fixed read helpers.
9. **H9 — Rich document import and file races** · [RelayFileTools.swift](../Sources/BrokMac/RelayFileTools.swift#L78-L85) and [RelayFileTools.swift](../Sources/BrokMac/RelayFileTools.swift#L169-L207)
   - `NSAttributedString(url:options: [:])` for HTML and WebArchive may fetch remote or local references outside `MacFiles.allows`. `DispatchQueue.main.sync` can stall the UI. The read lacks `O_NOFOLLOW` between `root()` and `read()`.
   - Remove HTML, HTM and WebArchive from this importer. Use explicit document types and `SafeFileRead.regularFile` with `NSAttributedString(data:...)` off the main thread or inside a sandboxed XPC helper.
10. **H10 — VM storage and checkpoint IDs** · [VirtualMachineProviders.swift](../Sources/BrokProviders/Computer/VirtualMachineProviders.swift#L95-L206)
    - An unvalidated `agentID` forms paths for directory creation, removal and copying.
    - Require `^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$` and verify canonical containment under `baseRoot.path + "/"`.
11. **H11 — Device adapter IDs** · [DeviceAdapterBridge.swift](../Sources/BrokMac/DeviceAdapterBridge.swift#L37-L79) and [RelayToolHost+Devices.swift](../Sources/BrokMac/RelayToolHost+Devices.swift#L375-L396)
    - A trimmed `adapter_id` selects directories for writable plugin data and code, `HOME` and working directory.
    - Require `^[a-z0-9][a-z0-9-]{0,63}$` and canonical containment under `adaptersRoot`.
12. **H12 — Git configuration and filters in turn snapshots** · [GitTurnSnapshots.swift](../Sources/BrokCore/ThreadAndTurns/GitTurnSnapshots.swift#L27-L99)
    - Git inherits the parent environment, repository hooks, monitoring, clean/smudge filters and pager settings. Repository metadata can be indirect.
    - Scrub the environment, require a real `.git` directory, isolate filters and set `GIT_CONFIG_NOSYSTEM=1`, `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `core.pager=cat` and `protocol.file.allow=never`.
13. **H13 — Sandbox profile defaults** · [AgentFileGuard.swift](../Sources/BrokKit/Agents/AgentFileGuard.swift#L244-L282), [AgentFileGuard.swift](../Sources/BrokKit/Agents/AgentFileGuard.swift#L558-L563) and [Plugins.swift](../Sources/BrokKit/Connections/Plugins.swift#L442-L460)
    - Allow-default profiles leave Mach IPC, Apple events, LaunchServices, pasteboard and `securityd` available. The parent has Automation entitlements. Setup and shell profiles allow direct outbound network traffic outside the proxy.
    - Use deny-default profiles for plugins and `startup.sb` and explicitly deny Apple events and sensitive Mach services for all CLI and shell profiles.
14. **H14 — Host Mac and Docker confinement** · [LocalComputerProviders.swift](../Sources/BrokProviders/Computer/LocalComputerProviders.swift#L48-L167) and [BrokToolDispatcher.swift](../Sources/BrokEngines/DirectBYOK/BrokToolDispatcher.swift#L232-L238)
    - Host execution only validates the working directory and inherits the environment. Docker reports mediated networking while running as root without network, capability or resource limits.
    - Use Seatbelt and a minimal host environment. For Docker use no network or mediated egress, `--cap-drop=ALL`, `--security-opt=no-new-privileges`, `--read-only`, `--user`, `--pids-limit`, `--memory` and `--cpus`.
15. **H15 — LocalExecution command classification** · [LocalExecution.swift](../Sources/BrokKit/Core/LocalExecution.swift#L43-L141)
    - The denylist misses piped shells, interpreter flags, heredocs, process substitution, newline-separated commands, output redirection, nested execution and several file, download, application and Git operations.
    - Prefer a narrowly defined read-only allowlist or a real POSIX/zsh lexer that fails closed on unknown constructs.
16. **H16 — Approval card truncation and script effects** · [MacTasks.swift](../Sources/BrokMac/MacTasks.swift#L45-L48), [IntelligenceContracts.swift](../Sources/BrokKit/Core/IntelligenceContracts.swift#L101-L131) and [ApprovalGate.swift](../Sources/BrokKit/Trust/ApprovalGate.swift#L370-L385)
    - The card shows a 1,500-character prefix while the hashed and executed script may reach 12,000 bytes. `scriptEffect` may classify a mixed script as a read when it finds get/count before file access, write, end-of-file changes, save, launch, POSIX file or delete operations.
    - Show the entire validated script in a scrollable card. Block or classify file changes before considering a read.

#### Browser scripts, container helper and release pipeline

17. **H17 — Form destinations and autofill** · [PageKit.js](../Sources/BrokMac/PageKit.js#L880-L913) and [PasswordCapture.js](../Sources/BrokMac/PasswordCapture.js#L146-L205)
    - Relative actions use `location.href` instead of `document.baseURI`. External submitters and per-field ownership are missed. `PasswordCapture` omits `formaction` and checks only one owner when username and password fields differ. `fillSecure` skips checks for unowned fields.
    - Check the base origin, `form.elements` and `document.querySelectorAll('[formaction]')`, then validate every target field and its owning form.
18. **H18 — exo-open wrapper** · [brok-helper.py](../Sources/BrokMac/Computer/brok-helper.py#L1961-L1985)
    - URI parsing truncates bare paths containing `#` or `?`. The original argument may survive unresolved paths. The desktop entry check scans only 4 KB, misses root equality and allows arbitrary schemes.
    - Parse URIs only with explicit schemes, resolve and use verified real paths, restrict schemes to HTTP, HTTPS and mailto, check exact root or descendant membership, and scan complete bounded files.
19. **H19 — Release workflow and installation guidance** · [release.yml](../.github/workflows/release.yml#L14-L118) and [page.tsx](../web/app/setup/page.tsx#L59-L61)
    - The audit reports builds without `BROK_NOTARIZE=1`, missing `SUFeedURL` and `SUPublicEDKey`, overwrite uploads with `--clobber`, workflow-wide write access, loose tags and installation instructions that remove quarantine without verifying checksums, using predictable temporary paths.
    - Enable Developer ID, notarization and Sparkle EdDSA in CI. Remove overwrite uploads, validate strict semantic version tags, scope write access to the release job and use `mktemp -d` plus mandatory signature and checksum checks.

### Medium findings

| ID | Reported issue | Locations in the supplied audit | Proposed fix |
| --- | --- | --- | --- |
| M1 | `hasTrustedOwnerIntent` defaults to true and `AgentProfile.allowedToolNames` is unenforced | `RuntimeBackendPort.swift:46`, `BrokDirectEngine.swift:61`, `AgentRegistry.swift:19`, `EngineRouter.swift:89` | Default to false and enforce the allowlist at advertisement and dispatch. |
| M2 | Fences cover literal ASCII tags only and miss Unicode lookalikes, role tokens and newlines in the source | `UntrustedDataFencing.swift:6–36` | Randomize delimiters per call, strip control characters in the source and normalize or escape markers. |
| M3 | OAuth JSON secrets evade redaction and HTTP error bodies lack bounds and scrubbing | `OAuth21PKCE.swift:238–337`, `SecretVault.swift:117–184`, `BrokDirectEngine.swift:335–347` | Extract JSON leaf tokens in `allSecretValues()`. Cap and redact HTTP errors. |
| M4 | Unverified support quotes, cross-scope `memory_read`, `history_search` and `swarm_post`, unfenced reads | `MemoryCurator.swift:83–115`, `MemoryStore.swift:311–488`, `BrokToolDispatcher.swift:104–152`, `LocalSwiftRuntime.swift:98–104` | Verify quote substrings and trusted owner provenance. Enforce team and thread scope and fence retrieved text. |
| M5 | Numeric traps in Retry-After, cron, JSON integer conversion and token expiry, unbounded SSE and JSON-RPC buffers | `HTTPTransport.swift:18–25`, `CronExpression.swift:121–156`, `JSONValue.swift:165–166`, `OAuth21PKCE.swift:346–347`, `SSEParser.swift:18–81` | Check finiteness, range and overflow. Bound buffers. |
| M6 | ACP children may survive Stop on macOS, missing cancellation on router exits | `JSONRPCTransport.swift:36–111`, `StopLadder.swift:36–48`, `EngineRouter.swift:145–184` | Use `POSIX_SPAWN_SETPGROUP`, verify PID and process group, cancel on error. |
| M7 | Full ACP environment, default write/bash permissions and BYOK keys in `OPENCODE_CONFIG_CONTENT` | `EngineRouter.swift:122–161`, `OpenCodeDriver.swift:22–103` | Allowlist environment entries, require a workspace, default writes and shell off, supply keys via protected file descriptor or `0600` file. |
| M8 | Appcast parsing lacks scheme and host restrictions and EdDSA extraction. GitHub URLs allow other repositories. | `UpdateFeedParser.swift:136–364` | Restrict downloads to HTTPS releases from `github.com/sam-eer12/brok-bot`, disable external entities with `.never` and require signatures. |
| M9 | Password filling lacks origin, HTTPS and password-type checks. Initial URL and navigation lack restrictions. | `LocalWebKitBrowserProvider.swift:25–159` | Check origin, HTTPS and password input atomically in JS, validate `initialURL` and attach a `WKNavigationDelegate`. |
| M10 | SQLite lacks no-follow, DB/WAL/SHM permissions and hardened pragmas. Errors reveal SQL or paths. | `SQLiteDatabase.swift:42–94` | Use `SQLITE_OPEN_NOFOLLOW`, `trusted_schema=OFF`, `secure_delete=ON`, directory/file modes `0700`/`0600` and redacted errors for Brok-owned storage. |
| M11 | Missing scheduled and webhook checks in ConnectionTools, ignored personal-read decision on replies and incomplete line break stripping | `ConnectionTools.swift:9–23,61,120,133,369`, `Connections.swift:269` | Mirror NativeConnectionTools checks, honor `notePersonalRead` failure and strip carriage returns and Unicode line breaks. |
| M12 | Built-in model host adopts a local responder on fixed port 39281 | `BuiltInModelHost.swift:183–242`, `BuiltInModel.swift:77–78` | Use an ephemeral port or private Unix socket with a random API key. |
| M13 | Silent SSH trust on first use, lost updates to known hosts and uncapped output | `ShellTransport.swift:91–101,276–370` | Require fingerprint approval, lock `known_hosts` with mode `0600` and bound output. |
| M14 | Vault and payment host matching accept public suffixes or shared roots. `PersonSaid` trusts an attached tab host. | `SecretVault.swift:68–79`, `FillGuard.swift:87–224` | Use public suffix checks or exact-host matching. Do not infer intent from an unmentioned attached tab. |
| M15 | Unreadable gate settings with an absent site can fall through to normal | `SiteRules.swift:89–94` | Check `unreadable` before address parsing. |
| M16 | Package exceptions reopen secret paths, case-sensitive patterns on APFS, broad writable CLI state, missing credential paths | `AgentFileGuard.swift:12–37,55–135,189–195,358–382,704–721` | Put secret denies after package allows, case-fold patterns, restrict `.gemini` and `.omp`, cover `.npmrc` and other credentials, fail closed after 32 symlink hops. |
| M17 | Provisioner XPC validates a client by PID | `Sources/BrokMacProvision/Entry.swift:30–55` | Use the kernel audit token with `kSecGuestAttributeAudit`. |
| M18 | Cursor driver restores access to the login keychain inside the sandbox | `CursorDriver.swift:28–39` | Isolate Cursor authentication from child shells. |
| M19 | Provider address resolution and connection occur separately, helper file races, unsafe page schemes, unpinned actions and reported helper/start hash mismatches | `DirectHTTPSession.swift:179`, `AnthropicDirectSession.swift:91`, `brok-helper.py:960–1025`, `PageKit.js:227–243`, `.github/workflows/*.yml`, `Dockerfile:14`, `ComputerExtras.swift:313–314` | Track **M19a** for address binding at connect time, **M19b** for no-follow and exclusive file operations, **M19c** for excluding JavaScript URLs from `staysHere`, **M19d** for pinning actions by SHA and disabling credential persistence and **M19e** for checking `brok-helper.py` and `brok-start.sh` pins in CI. |

### Low findings

The original report grouped these by topic. The IDs below let each group move through a checkpoint.

- **L1 — Speech recognition** · `AppleOnDeviceSTT.swift:56–58`. Fail closed when local recognition is unavailable to prevent silent cloud fallback.
- **L2 — Relay hooks** · `RelayHookServer.swift:122,158,189–192`. Check Host and Origin, authenticate before revealing paused status, serialize JSON errors and prefer header-only authentication over path secrets.
- **L3 — Blocking pipes and reads** · `GitTurnSnapshots.swift:88–92`, `NativeMacConnectors.swift:196–198`, `LocalComputerProviders.swift:100–111` and `BrowserIPC.swift:104–155`. See P5.
- **L4 — Approval lifecycle** · `ApprovalGate.swift:40–178`. Enforce timeouts, reject duplicate approval IDs, check task cancellation and turn identity on consumption, and prune issued approvals.
- **L5 — Artifact HTML** · `BundledResources.swift:6–35`. Add `base-uri 'none'` and `form-action 'none'` to the sandboxed artifact CSP.
- **L6 — Child environment** · `ClaudeShell.swift:46–110`. Scrub dynamic loader variables, Node and Python startup options, CLI configuration overrides, bearer and authorization entries. Tighten `sandboxEnvelope`.
- **L7 — Home staging** · `checkpoint.py:152–362`. Require `require_seal=True` in `stage_home()`.
- **L8 — Swarm worktrees** · `SwarmWorktree.swift:32–107`. Harden Git settings and use `lstat` on `info/exclude`.
- **L9 — Proxy limits** · `brok-helper.py:1350–1366`. Bound concurrent connections on the loopback proxy at port 3128.
- **L10 — Accessibility state** · `FrameBridge.swift:261–266` and `PageAX.swift:234–253`. Read current element title, role and enabled state directly instead of trusting supplied labels.
- **L11 — Temporary files and secrets** · `GateSettings.swift:152–153`, `DocumentAttachments.swift:122–194,319`, `BrowserImport.swift:504–518`, `ManagedLocalServer.swift:16–18`, `Transport.swift:145–155`, `BrokAgent/main.swift:153–157,229–238` and `CodexDriver.swift:153–211`. Set restrictive permissions at creation, preserve them across replacement and keep secrets out of command-line arguments.
- **L12 — Additional hardening**
  - **L12a** · `KeychainItem.swift:39–47` and `SecretVault.swift:70–75`. Prefer `SecItemUpdate` before deletion.
  - **L12b** · `NavigationTrust.swift:125–316`. Warn on HTTP Basic and Digest authentication.
  - **L12c** · `UntrustedText.swift:36–38`. Escape `ref`.
  - **L12d** · `ComputerHost+Tools.swift:36–68`. Align SSH container and direct SSH approvals.
  - **L12e** · `TLSClientHello.swift:38–90`. Reject SSL 3.0 and duplicate SNI.
  - **L12f** · `PageKit.js:373` and `PageToolBridge.swift:25,43`. Avoid wildcard `postMessage` targets.
  - **L12g** · `release.sh:30–83`. Validate semantic versions, require HTTPS and reconcile `--archive` with `verify_package.py`.
  - **L12h** · `web/next.config.ts`. Add CSP, frame, content-type and referrer policy headers.
  - **L12i** · `SQLiteRows` in `SessionHistory.swift:585–588`. Require `sqlite3_step == SQLITE_DONE` so errors cannot return partial rows as complete.

### Controls the report marked clean

Preserve the following behavior during remediation.

- `EphemeralHTTP` without redirects, cookies or caching, and `ConnectGate` with double resolution and address pinning.
- `ApprovalGate` canonical single-use SHA-256 tokens and `KeychainItem` / `SecretVault` device-only storage.
- `SafeFileRead` no-follow and file descriptor checks, `PageUpload` staging digest checks on both sides of a card, and `TableFile` XML entity restrictions and in-memory ZIP lookup.
- Parameterized `Connections.swift` AppleScript values with a `v` prefix, `PasswordCapture` main-frame checks, `Brok.entitlements` without JIT or library validation exceptions, and the absence of API routes and `dangerouslySetInnerHTML` in `web/app/`.

## Part 2 — Performance bottleneck audit

### High-impact bottlenecks

| ID | Bottleneck | Reported locations | Reported impact | Proposed fix |
| --- | --- | --- | --- | --- |
| P1 | Per-request `URLSession` creation and invalidation | `DirectHTTPReply.swift:64–65`, `AnthropicDirectSession.swift:224–225`, `Browser+Security.swift:248`, `RelayOrchestrator+Watches.swift:180` | Repeated DNS, TCP and TLS setup, estimated 100–400 ms each for up to 64 rounds | Share ephemeral sessions within provider and timeout boundaries. Cancel individual tasks. |
| P2 | Byte-at-a-time `AsyncBytes` reads and UTF-8 corruption | `DirectHTTPReply.swift:74–143`, `AnthropicDirectSession.swift:231–234`, `Browser+Security.swift:257–261`, `HTTPTransport.swift:56–62`, `BrokDirectEngine.swift:356` | Up to 8 million async steps, repeated JSON processing, 256-byte flushes can split multibyte characters into U+FFFD | Stream raw 8–64 KB `Data` chunks via `URLSessionDataDelegate` into a bounded `AsyncThrowingStream`. Carry incomplete UTF-8 sequences forward. |
| P3 | Quadratic front deletion in `SSEParser` | `SSEParser.swift:30–42` | `removeSubrange` shifts the remainder per line. CRLF split across chunks fails. | Use a byte buffer and read cursor with amortized compaction. |
| P4 | 60–120 Hz UI reparsing and cache churn | `ChatParts.swift:1102–1196`, `StreamRenderScheduler.swift:17`, `MessageBubbles.swift:112–113`, `MessageRenderingCache.swift:37–94`, `ReferenceShell.swift:598–635` | Display ticks rescan prefixes, miss four caches with linear minimum searches, repeat Markdown, regex and TextKit layout, and trigger scrolling on full-string changes | Target 15–30 Hz or freeze completed blocks and update the tail. Use O(1) LRU eviction, avoid caching partial output, track append offsets and scroll on revision or byte count. |
| P5 | Waiting for exit before draining pipes | `GitTurnSnapshots.swift:88–92`, `NativeMacConnectors.swift:195–198`, `RelayOrchestrator+Watches.swift:160–169`, `MacTasks.swift:183–185`, `PullRequestStore.swift:77–80` | Deadlocks around 64 KB of stdout or stderr and blocks cooperative threads | Drain both pipes concurrently with bounded retention and async `terminationHandler`. |
| P6 | Full reads before slicing | `NativeMacConnectors.swift:285–290`, `RelayFileTools.swift:108–111`, `RelayOrchestrator+Watches.swift:182–185`, `ModelSourceWatcher.swift:152`, `ComposerContext.swift:475` | Multi-GB files or responses enter memory before `prefix(maxBytes)` | Use `FileHandle.read(upToCount:)`, `SafeFileRead.regularFile` and streaming cancellation. |
| P7 | JSON vectors, full scans, per-row decoding, repeated DB opens and autocommit | `SemanticIndex.swift:72–134`, `SemanticSearchService.swift:40–87` | Estimated 4–5× storage, a decoder and sort per row, DB reopened for each call | Store normalized Float bytes, use `vDSP_dotpr`, reuse connections, batch writes in transactions and maintain a bounded min-heap. |
| P8 | Background CPU and energy wakeups | `BrokProcessHost.swift:97–203`, `DevServerMonitor.swift:26–144`, `DevServerPorts.swift:8–44`, `FnKeyWatch.swift:16–43`, `ScreenTrailWatch.swift:24–58` | 10 Hz PID scans and 16 KB allocations per CLI, two `lsof` calls and repeated regex compilation every 5 s, 20 Hz key polling, synchronous accessibility work every 3 s on the main actor | Share or back off timers, cache configs by mtime, precompile regexes, pause while inactive or asleep, consider `libproc`, suspend key watching on sleep and move accessibility queries off the main actor. |

### Medium and low bottlenecks

The source groups its remaining performance findings into eight topics, tracked here as **PL1–PL8**.

- **PL1 — Polling in place of events** · `LocalComputerProviders.swift:100–111`, `ComposerContext.swift:506–511`, `HarnessRegistry.swift:796–810`, `CodexAppServerHost.swift:59`, `ShellTransport.swift:92–100`, `ProcessGroup.swift:43`, `PageAX.swift:136`.
- **PL2 — SQLite churn and statement reuse** · `NativeMacConnectors.swift:219`, `SessionHistory.swift:564–589`, `SQLiteDatabase.swift:111–186` (move column names outside the row loop), `MemoryStore.swift:446–488` (batch `importMarkdown` in one transaction), `ChatRegistryStore.swift:113–116` (use a set for seen entries).
- **PL3 — Quadratic strings and arrays** · `AnthropicWire.swift:233–235` and `OpenAIWire.swift:381–434` (streamed tool argument copies), `Connections.swift:824–856` (array allocation at every attributed-body offset), `RelayPanel+Timeline.swift:1034,1053`, `MessageBubbles.swift:126,247`, `MessageContent.swift:118–682`, `SelectableMessageText.swift:35,128–129`, `ChatBubbles.swift:34–144`.
- **PL4 — Repeated formatter and encoder allocation** · `RelayFileTools.swift:153`, `ConnectionTools.swift:406,492`, `Connections.swift:321`, `NativeMacConnectors.swift:74,94`, `MemoryStore.swift:493,580`, `ProactivityObserver.swift:67`, `BrokScheduler.swift:137,185` (cache parsed cron expressions), `DirectHTTPSession.swift:148–205`, `AnthropicDirectSession.swift:295–302` (avoid double JSON encoding of base64 images).
- **PL5 — Unbounded collections and streams** · `ProactivityObserver.swift:36` (`seenDedupeKeys`), `EvidenceSelector.swift:37–38`, `LocalSwiftRuntime.swift:72`, `HTTPTransport.swift:51`, `BrokProcessHost.swift:72`.
- **PL6 — Idle timers and synchronous launch work** · `UsageStats.swift:60–85`, `StartupAndSleep.swift:38–42`, `main.swift:66–104`, `Agent.swift:257–265`, `CodexAppServerHost.swift:79–81`, `ModelSourceWatcher.swift:101–119`, `SessionLogWatcher.swift:108,179`, `SaveCoalescer.swift:21–93`.
- **PL7 — Main-thread attachment processing** · `DocumentAttachments.swift:171–200,310–325` runs thumbnailing and JPEG encoding on the main actor. Pasting round-trips from TIFF to PNG, disk, `CGImageSource` and JPEG.
- **PL8 — Bundle size** · `Package.swift:77–82` packages `Wallpapers/` (5.0 MB, consider HEIC/JPEG), `Fonts/` (2.2 MB, 16 static fonts, consider variable fonts), `Catalog/models-dev.json` (1.9 MB uncompressed) and `Computer/cua-driver-crates.md` (945 KB).

## Part 3 — Plan for using Brok Bot inside macOS Messages

### Goal and platform assumptions

Allow the user to chat directly with Brok Bot inside Apple's macOS Messages app using the following features.

1. A dedicated Settings toggle, off by default and persisted in `GateSettings`.
2. Brok's default model from Settings › AI apps › “Brok thinks with” via `RelayOrchestrator.assistantEngine`.
3. The running app's tool backend, including `RelayToolHost`, `ConnectionTools`, `NativeConnectionTools`, MCP, Composio, browser and file tools, guarded by `TurnFrame` and `ApprovalDoor`.
4. Files sent from Brok Bot to Messages and files staged in Brok Bot for a Messages-triggered turn to read or upload through `BrowserModel.upload`.

> [!IMPORTANT]
> The supplied design assumes no official background Messages bot API or iMessage extension runtime on macOS. It proposes the local, user-consented paths already used by `Connections.swift`. Confirm compatibility on supported macOS versions before rollout.
>
> - **Inbound** — Read-only monitoring of `~/Library/Messages/chat.db` and its WAL with Full Disk Access, using `FullDiskAccessNotice` and `MessagesStore`.
> - **Outbound** — Parameterized `/usr/bin/osascript` with an argument terminator and the user's Automation → Messages permission.
> - **Optional companion** — A “Send to Brok Bot” Shortcut or App Intent for users who prefer to avoid Full Disk Access.

> [!CAUTION]
> The report identifies **C1, M11 and H7** as prerequisites for inbound turns. Resolve approval behavior, scheduled/webhook access, personal-read checks and the AppleScript argument boundary before enabling inbound Messages. The [work plan](SECURITY_PERFORMANCE_MESSAGES_PLAN.md) also tracks the report's five overall release priorities.

### Architecture overview

```mermaid
flowchart LR
    subgraph Messages["macOS Messages.app"]
        SelfChat["Allowlisted chat<br/>Self-chat and @brok by default"]
        ChatDB["chat.db and chat.db-wal"]
    end
    subgraph BrokApp["Brok Bot app (BrokMac)"]
        Toggle["Settings toggle<br/>GateSettings.messagesBridge"]
        Watcher["MessagesBridgeService<br/>File events and cursor"]
        Ledger["WorkLedger<br/>imsg:guid"]
        Staging["BridgeAttachmentQueue<br/>ComposerContext, 0600 and SHA-256"]
        Relay["RelayOrchestrator<br/>Dedicated Messages thread"]
        Engine["Default model<br/>assistantEngine(mainProfile)"]
        Tools["RelayToolHost<br/>ApprovalDoor and TurnFrame"]
        Sender["MessagesBridgeSender<br/>Async osascript"]
    end
    SelfChat --> ChatDB
    ChatDB -->|"Read-only, no follow"| Watcher
    Toggle -->|"Enable or cancel"| Watcher
    Watcher -->|"Allowlist and loop guard"| Ledger
    Ledger --> Relay
    Staging -->|"TurnAttachments.stage"| Relay
    Relay --> Engine
    Engine <--> Tools
    Relay -->|"Reply or optional file"| Sender
    Sender --> SelfChat
```

### Step 1. Settings and configuration

Add the following keys in [Connections.swift](../Sources/BrokKit/Connections/Connections.swift#L26-L53), stored in `GateSettings.shared`. Unreadable settings must leave the bridge disabled.

| Key | Type and default | Purpose |
| --- | --- | --- |
| `brok.connections.messagesBridge` | Bool, false | Master “Chat with Brok in Messages” switch |
| `brok.connections.messagesBridge.chatGUID` | Optional String, nil | One selected conversation, preferably a self-chat or dedicated chat |
| `brok.connections.messagesBridge.allowedHandles` | String array, empty | Self only by default, otherwise explicit normalized phone or email matches through `Connections.sameHandle` |
| `brok.connections.messagesBridge.triggerPrefix` | String, `@brok` | Require an explicit trigger so ordinary texts and replies do not launch turns |
| `brok.connections.messagesBridge.route` | Optional `AssistantRoute`, nil | Follow the default model unless the user picks an override |
| `brok.connections.messagesBridge.acceptInboundAttachments` | Bool, false | Separate opt-in for files arriving from Messages |

- Place a card in Marketplace › On this Mac › Messages in [ConnectionSettings.swift](../Sources/BrokMac/ConnectionSettings.swift#L144-L184). Reuse Full Disk Access and Automation rows, a privacy confirmation `NSAlert` and the chat picker.
- Add search terms `messages`, `imessage`, `chat`, `bridge`, `bot` and `toggle` in [SettingsSearch.swift](../Sources/BrokMac/SettingsSearch.swift#L113-L117). Add a status link in `RelayAnyAppSettings` under Settings › Assistants › Ask from any app.
- Switching off immediately stops the file watcher, cancels queued bridge turns and purges temporary outbound files.
- Prompt for “Keep Brok in the menu bar” through `RelayOrchestrator.menuBar` so the bridge can continue after the window closes.

### Step 2. Inbound watcher and loop prevention

Extend [Connections.swift](../Sources/BrokKit/Connections/Connections.swift#L744-L856) with `MessagesStore.messagesSince(at:chatGUID:afterRowID:limit:)` returning row ID, GUID, direction, handle, date, text and attributed body. When inbound files are enabled, join attachment GUID, filename, MIME type and total bytes.

Reuse a read-only SQLite connection with `SQLITE_OPEN_NOFOLLOW`, `trusted_schema = OFF` and an explicit `SQLITE_DONE` check. Busy or incomplete reads must never truncate or skip messages. Eliminate repeated array allocations in `MessagesStore.text(_:archived:)`.

Add a `MessagesBridgeService` actor in `Sources/BrokMac/MessagesBridgeService.swift`.

- On first enable, snapshot `SELECT MAX(ROWID) FROM message` to exclude existing history.
- Watch `chat.db-wal` and `chat.db` with `DispatchSource.makeFileSystemObjectSource` and roughly 250 ms of debounce. Use a 15-second fallback timer only while enabled and awake. Handle `NSWorkspace.didWakeNotification`.
- Admit messages only after all of the following checks.
  1. The master switch is on and `relay.state.paused` is false. Stop Everything pauses the service immediately.
  2. The exact selected chat GUID matches. Do not admit arbitrary group chats.
  3. The sender is explicitly allowed, or `is_from_me == 1` for the designated self-chat.
  4. The message starts with the configured prefix, such as `@brok ` or `/brok `.
  5. Record the outbound `Brok › ` prefix and a durable SHA-256 fingerprint of text and send time in SQLite. Ignore replies with that prefix and fingerprint matches.
  6. Enqueue `imsg:\(row.guid)` in `WorkLedger` before execution to deduplicate across restarts and WAL checkpoints.
  7. Limit each chat to 15 turns per hour and one concurrent turn. Support `/stop` to cancel an in-flight turn.

### Step 3. Default model and connected tools

- Derive a dedicated Brok conversation ID such as `messages-\(sha256(chatGUID).prefix(12))`. Show a Messages badge in the sidebar for transcripts and approvals.
- Resolve `relay.assistantEngine(relay.team.mainProfile, route: configuredOverrideRoute)` in [AssistantBoard.swift](../Sources/BrokMac/AssistantBoard.swift#L335-L350) to track provider, model and effort. Use a built-in fallback only when explicitly configured and available.
- Add `AgentHistoryRun.Initiator.messagesBridge` and reuse [Agent+Dispatch.swift](../Sources/BrokMac/Agent+Dispatch.swift#L118-L250). The proposed target is shown below.

```swift
DispatchTarget(
  mode: .anywhere, provider: engine.provider, model: engine.model, effort: engine.effort,
  actions: true, edits: false, mac: true, relay: true, attached: stagedAttachments,
  initiator: .messagesBridge, byPerson: false
)
```

The proposal expects `byPerson: false` combined with `TurnFrame` and `ApprovalDoor` to produce the following behavior. Validate these expectations explicitly in the [routing checkpoint](SECURITY_PERFORMANCE_MESSAGES_PLAN.md#phase-8-routing-and-replies).

- Permitted reads, web research, memory recall, drafts and calculations can return answers to the chat.
- High-risk effects including email, SMS, deletion, payment, upload, destructive shell commands and Vault access require a Mac approval card and notification. Messages text such as “YES” can never approve an action. Send a short “Brok › Approval needed in Brok Bot on your Mac to continue” notice with a safe summary.
- Mark the thread `readPersonal` when Mail, Messages, Calendar or Local Files are used to maintain computer isolation.
- Fence incoming message and attachment text with `UntrustedText.wrap("messages", ...)`. Apply `AgentPrivacy.redact` and `Connections.hidingCodes` to outgoing replies to keep secrets and one-time codes out of Messages and synced history.

### Step 4. File upload flows

Use `ComposerContext.readDocument`, `readPicture`, `TurnAttachments.stage`, `SafeFileRead.regularFile`, `FileKinds.signatureMatches` and [PageUpload.swift](../Sources/BrokMac/PageUpload.swift).

**A. Stage in Brok Bot for the next Messages turn**

- Offer “Send to Messages” and “Stage for next Messages turn” on attachment chips in `BrokSurface`, the composer or `TaskShelf`.
- Make a symlink-free copy in a private `0700` bridge staging directory with `0600` files. Enforce `TurnAttachments.limit(forName:)`, check magic bytes, remove image EXIF by JPEG re-encoding off the main actor and store the SHA-256 digest in `BridgeAttachmentQueue`.
- Supply the next turn with staged `PageContext.Document` or `Picture` items via `DispatchTarget.attached` and `TurnAttachments`. Allow reading and summarization, and require a Brok Bot approval card before any `BrowserModel.upload`.
- Expire unconsumed items after one hour or when the switch turns off.

**B. Send a file from Brok Bot into Messages**

The proposal calls for `MessagesBridgeSender.sendFile(to:fileURL:caption:)` and a `messages_send_file` tool. The submitted AppleScript sketch illustrates recipient and service selection. It depends on the existing value-decoding helper `v`. It does not by itself implement chat validation, approval, caption handling or file checks.

```applescript
on run argv
  set targetHandle to my v(item 1 of argv)
  set filePath to my v(item 2 of argv)
  set useSMS to ((my v(item 3 of argv)) is "1")
  tell application "Messages"
    if useSMS then
      set svc to first account whose service type is SMS
    else
      set svc to first account whose service type is iMessage
    end if
    send (POSIX file filePath) to participant targetHandle of svc
  end tell
  return "ok"
end run
```

- Always pass `"--"` before arguments, strip NUL characters and prefix values with `"v"`. Use asynchronous termination, bounded concurrent pipe draining and a 60-second timeout.
- Accept only copied, validated `0600` regular files in `ComposerContext.attachmentRoot`. Never accept a raw model-supplied path. Require the in-app approval card and `maxSendsPerTask` for tool calls.
- Split text exceeding `Connections.maxMessageText` (4,000 characters) at paragraph boundaries into at most three bubbles, or optionally stage a protected Markdown or text attachment.

**C. Accept files from Messages into Brok Bot**

- Keep this separate opt-in off by default. Query `attachment.filename` through `message_attachment_join`.
- Resolve strictly inside `~/Library/Messages/Attachments/`. Use `SafeFileRead.regularFile` with `O_NOFOLLOW` and `fstat` for regular files. Enforce the size limit, reject HTML, HTM, WebArchive and executables, and check `FileKinds.signatureMatches`.
- Re-encode images off the main actor, copy into `ComposerContext.attachmentRoot` with `0600` permissions and fence extracted text as untrusted data.

### Step 5. Verification and test plan

**Unit tests proposed for BrokCoreTests and BrokHarnessTests**

- Confirm the switch defaults off and unreadable `gates.json` fails closed.
- Reject outbound prefixes and fingerprints, wrong triggers, unauthorized handles and group chats.
- Cover empty, malformed and large attributed bodies, bounded parsing and `SQLITE_DONE` handling.
- Verify durable `imsg:<guid>` deduplication across restarts.
- Check sender argument termination, NUL removal, staging confinement and secret and code redaction.
- Prove that Messages turns with `byPerson: false` require Mac approval for sends, deletion, uploads, shell effects and payments.

**Manual macOS QA proposed in the report**

1. Enable without Full Disk Access and confirm a guided banner opens System Settings without crashes or repeated prompts.
2. In self-chat, use `@brok summarize my calendar`. Check default model selection, the Calendar tool and one reply without an echo.
3. Stage a PDF or PNG in Brok Bot and ask `@brok summarize the file I staged`. Verify text or vision handling and approval before browser upload.
4. Request an email send or file deletion. Verify the approval notice, decline in Brok Bot and confirm “yes” in Messages never approves.
5. Switch off or press Stop Everything (`⌃⌥⌘.`). Verify the watcher stops, queued work is cancelled and staging is cleared.
6. Check that AppleScript runs asynchronously without UI freezes and the WAL watcher consumes negligible idle CPU.

### Step 6. Implementation footprint from the proposal

| Layer | Files | Proposed change |
| --- | --- | --- |
| Rules and DB | [Connections.swift](../Sources/BrokKit/Connections/Connections.swift) | Settings keys, sender and prefix checks, incremental reads, attributed-body parsing and fixed file script |
| Security prerequisites | [ApprovalDoor.swift](../Sources/BrokKit/Trust/ApprovalDoor.swift), [ConnectionTools.swift](../Sources/BrokMac/ConnectionTools.swift), [NativeMacConnectors.swift](../Sources/BrokProviders/Connectors/NativeMacConnectors.swift) | C1, M11 and H7 |
| Bridge service | `Sources/BrokMac/MessagesBridgeService.swift` (new) | File watcher, loop protection, rate limit, ledger, redaction and async sender |
| File staging | `Sources/BrokMac/MessagesBridgeFiles.swift` (new), [DocumentAttachments.swift](../Sources/BrokMac/DocumentAttachments.swift) | Queue, file confinement and off-main image processing |
| Dispatch hook | [Agent+Dispatch.swift](../Sources/BrokMac/Agent+Dispatch.swift), [RelayOrchestrator.swift](../Sources/BrokMac/RelayOrchestrator.swift) | Messages initiator and default engine selection |
| Settings | [ConnectionSettings.swift](../Sources/BrokMac/ConnectionSettings.swift), [SettingsSearch.swift](../Sources/BrokMac/SettingsSearch.swift), [RelaySettings.swift](../Sources/BrokMac/RelaySettings.swift) | Consent, switch, chat, prefix, handle, inbound attachment opt-in and search |
| Tests | [BrokCoreTests](../Tests/BrokCoreTests/), [BrokHarnessTests](../Tests/BrokHarnessTests/) | Admission, loops, deduplication, redaction, path confinement and approvals |
