# Brok Bot security, performance and Messages work plan

**Messages admission is in fixture development.** The initial **C1, M11 and H7** changes are in place. [Phase 7 evidence](#phase-7-evidence) tracks the self-chat setup and receive-only tests. Live Messages remains disabled.

[Supplied audit and integration proposal](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md) · [Original implementation roadmap](IMPLEMENTATION_PLAN.md) · [Existing remediation work](REMEDIATION_AND_MIGRATION_PLAN.md) · [Verification commands](#verification-commands)

> [!IMPORTANT]
> This is a proposed engineering sequence for the supplied report. Its severity counts, performance estimates and platform assumptions still need verification. Keep unpatched details and evidence private under [SECURITY.md](../SECURITY.md). Use synthetic messages, attachments, secrets and provider responses for automated tests.

## Checkpoint log

Each row is a handoff. Claim a phase by adding an owner and changing its state to **In progress**. Mark it **Passed** only when its exit check passes and the row links to dated, redacted evidence for the tested revision. Use **Blocked** with the failing check and next action when work stops. If a later change breaks a checkpoint, reopen it and hold its dependents.

| Checkpoint | Deliverable | Requires | State | Owner | Evidence or blocker |
| --- | --- | --- | --- | --- | --- |
| [CP0](#phase-0-baseline) | Baseline and decision table | — | In progress | — | [Baseline evidence](#phase-0-evidence) |
| [CP1](#phase-1-approvals-and-native-sends) | Approval and send prerequisites | CP0 | In progress | — | [Approval and native send evidence](#phase-1-evidence) |
| [CP2](#phase-2-update-and-release-integrity) | Verified update and release path | CP0 | Waiting | — | — |
| [CP3](#phase-3-tools-browser-and-private-data) | Tool, browser and data boundaries | CP1 | Waiting | — | — |
| [CP4](#phase-4-execution-and-storage) | Execution and storage controls | CP0 | Waiting | — | — |
| [CP5](#phase-5-streaming-and-rendering) | Correct, measured streaming | CP0 | Waiting | — | — |
| [CP6](#phase-6-resource-use-and-indexing) | Bounded I/O, indexing and idle work | CP0 | Waiting | — | — |
| [CP7](#phase-7-messages-admission) | Settings and receive-only fixtures | CP1, Phase 4 task 4 | In progress | Codex | [Consent and fixture evidence](#phase-7-evidence) |
| [CP8](#phase-8-routing-and-replies) | Default model, tools and simulated replies | CP3, CP5, CP7, Phase 6 task 1 | Waiting | — | — |
| [CP9](#phase-9-files) | Three isolated file flows | CP8 | Waiting | — | — |
| [CP10](#phase-10-macos-pilot-and-release) | Consented pilot, rollback and release decision | CP0–CP9 | Waiting | — | — |

**Work order.** Prioritize CP1 and CP2. After CP0, the updater, execution controls and performance work can proceed alongside the approval fixes. Land each numbered task as a focused change with its regression tests. A dependency on a single task needs evidence for that task only. For example, the Messages fixtures can proceed while the search index work continues.

**Release decisions**

- **Next release without the bridge** requires CP0–CP5, the release checks below and no outstanding release blockers. This covers the [five priorities](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#executive-summary). Keep bridge access disabled and exclude unfinished bridge entry points.
- **Bridge development** uses a temporary database, fake clock, fake sender and fixture model through CP9. CP1 is mandatory before any inbound dispatch. CP7 alone grants no permission to invoke a model or send a reply.
- **Live pilot** starts only in CP10, with explicit local consent and one verified self-chat. **Release with Messages** requires CP10, with the master switch and inbound files still off by default. Keep external senders, groups, SMS fallback and the optional Shortcut out of the initial pilot.

## Phase 0. Baseline

**Deliverable** — A reproducible starting point and an agreed policy for each action. The planning snapshot is `f153e6f`, version `1.0.1`. Refresh both when implementation starts.

1. [x] Record revision, macOS, hardware architecture, Swift/Xcode, build type and existing failures from the [verification commands](#verification-commands). Record the same environment with each comparison.
2. [ ] For each [security](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#part-1--security-vulnerability-audit) and [performance](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#part-2--performance-bottleneck-audit) ID, record the responsible component, expected behavior and status in the private work log. Use **Open**, **Fixed with evidence**, **Already covered with evidence** or **Deferred with owner and date**. Split grouped IDs where fixes land separately. A deferred blocker keeps its checkpoint open.
3. [x] Write the expected decision table for safe reads, personal reads, external writes, uploads, shell, settings, Vault and payments. Reconcile the [product requirements](PRD.md#48-safety-trust-gate--configurable-autonomy-dial) with [AssistantCoreChecks+ApprovalDoor.swift](../Sources/BrokMac/AssistantCoreChecks+ApprovalDoor.swift).
4. [ ] Capture the [performance baseline](#performance-scorecard) and set the acceptance budget for each metric before optimization. Prepare synthetic chat, WAL, attachment, provider stream and process fixtures. Record how to restore the test library and last verified build.

**CP0 passes when** another developer can rerun the fixtures, identify pre-existing failures and read the expected decision for every cell. If a baseline is missing, leave its comparison open.

### Phase 0 evidence

Baseline recorded 2026-12-19 at `f153e6f` on macOS 27.3 (26C62), ARM64, with Xcode 27.2 (27B52) and Apple Swift 6.4.2. Repository guards, the debug build and all 105 Swift tests passed. The app's existing `allowAll` check expected Allow all on new installs even though the code already set Smart Trust. The Phase 1 changes reconcile the affected checks with that default. Performance measurements and the remaining finding triage are open.

### Approval decision table

Hard boundaries, site rules, tool permissions and the live turn apply before a step can run. Only the person in Brok can approve a card.

| Ordinary interactive action | Ask every step | Smart Trust | Allow all |
| --- | --- | --- | --- |
| Read, scroll or navigate | Run | Run | Run |
| Personal read | Run with the connection grant and required personal-data mark | Same | Same |
| External send, post, delete or other risky change | Ask | Ask | Run within grants and caps |
| Host command, installation or settings change | Ask | Ask | Run where the tool's own permission allows |
| Person-only effect, including file upload | Ask | Ask | Ask |
| Password or private store | Secure entry or deny under the existing boundary | Same | Same |
| Payment without specific coverage | Request the dedicated payment confirmation | Same | Same |

For scheduled turns, connection access also requires the separate scheduled grant. Refuse person-only effects in unattended turns and defer cards that can wait. Webhook turns cannot use the native connections. Messages will use its own policy in Phase 8. The current bridge plan allows only the verified chat and requires a Mac approval for side effects.

## Phase 1. Approvals and native sends

**C1 · M11 · H7 · L4 · M15** — Start here after CP0. Work through these three changes in order.

1. [x] **Enforce the decision table.** [ApprovalDoor.swift](../Sources/BrokKit/Trust/ApprovalDoor.swift) applies `mustAsk` at Smart Trust and requires a person for person-only effects at every level. [BrokCore approvals](../Sources/BrokCore/TrustAndVault/ApprovalGate.swift) time out, reject repeated IDs and bind pre-issued tokens to the original turn. Unreadable settings cause site policy to fail closed.
2. [x] **Apply connection policy before work.** [ConnectionTools.swift](../Sources/BrokMac/ConnectionTools.swift) and [NativeConnectionTools.swift](../Sources/BrokMac/NativeConnectionTools.swift) check unattended grants and webhook restrictions. Reply paths honor failed personal-read marks. Native app grants default off and saved preferences still apply. The send budget reserves an attempt immediately before delivery at either approval level.
3. [x] **Harden Mail and Messages arguments.** [NativeMacConnectors.swift](../Sources/BrokProviders/Connectors/NativeMacConnectors.swift) validates one destination, terminates options before passing values and rejects embedded NULs. The [fixed BrokKit scripts](../Sources/BrokKit/Connections/Connections.swift) keep their existing value prefix and also terminate options. A local argument echo covers the process boundary. The shared bounded runner is tracked in CP6.
4. [ ] **Verify the full connector path with a fake sender.** Simulate denied, expired and cancelled cards, authority changes while waiting and simultaneous attempts at the send limit. Record zero outbound effects for each refusal and no delivery beyond the cap.

**CP1 passes when** the decision table, `approvalDoor`, `turnFrame`, `connectionStates` and connector regressions agree. With a fake transport, denial, timeouts and cancelled turns cause zero sends. Both approval paths stop at `Connections.maxSendsPerTask`, including simultaneous attempts at the limit. Scheduled and webhook reads without grants are denied. Keep affected actions disabled if the policy cannot be evaluated.

### Phase 1 evidence

On 2026-12-19, the working tree based on `f153e6f` built successfully in Xcode 27.2. Repository guards, 110 Swift tests and nine focused app suites passed. The app approval table checked 9,576 combinations. Tests exercised approval expiry, duplicate IDs, turn matching, Stop, native app defaults, unreadable site settings, send budget refills and a local AppleScript argument echo. The follow-up app check for the swarm reached the unrelated `peer_swarm` parser assertion after its trust defaults passed. The full fake-sender workflow and live Messages verification remain open.

## Phase 2. Update and release integrity

**C2 · H19 · M8 · M19d–e · L12g–h**

1. [ ] In [UpdateFeedParser.swift](../Sources/BrokCore/Support/UpdateFeedParser.swift) and [Updates.swift](../Sources/BrokMac/Updates.swift), select one supported verification path. Require an approved HTTPS release origin, safe single-component names, an asset-bound checksum, authenticated update metadata and the expected app signing identity. Validate the extracted bundle and preserve quarantine. Reject missing or ambiguous evidence before replacing anything.
2. [ ] Remove privileged execution from mutable staging. Use a verified helper with protected staging and revalidation, or stop at a verified manual install when the destination requires elevation. Rehearse interruption and recovery while keeping the previous verified app available.
3. [ ] Align [release.yml](../.github/workflows/release.yml), [release.sh](../scripts/release.sh), [build.sh](../scripts/build.sh), [verify_package.py](../scripts/verify_package.py), the [README installation steps](../README.md) and the [setup page](../web/app/setup/page.tsx). Cover signed and notarized artifacts, Sparkle feed/key configuration, pinned actions, minimal write permissions, immutable versioned uploads, helper hash checks and HTTPS installation guidance. Reconcile the archive flag and web headers.

**CP2 passes when** a privately signed candidate installs and launches, and missing checksums, invalid metadata, wrong signer, altered assets and interrupted installation leave the previous verified app usable. Record identity, notarization, checksum, helper-pin and rollback results. Packaging alone cannot close CP2. If signing infrastructure is unavailable, hold publication and automatic installation.

## Phase 3. Tools, browser and private data

**H1–H6 · H8–H9 · H17 · M1–M4 · M9 · M14 · M19a,c · L2 · L5 · L10 · L12a–c,f**

1. [ ] **Templates and files first.** Share a single-pass renderer between [CapabilityHost.swift](../Sources/BrokMac/CapabilityHost.swift) and [RestSandboxTransport.swift](../Sources/BrokMac/RestSandboxTransport.swift). Use typed JSON, encoded URL segments, structured shell arguments, explicit approval and redacted output. In [RelayFileTools.swift](../Sources/BrokMac/RelayFileTools.swift) read bounded regular files by descriptor and use explicit, offline document types. Keep active HTML and WebArchive out of rich import.
2. [ ] **Tool identity and permissions.** In [MCPClient.swift](../Sources/BrokCore/Connectors/MCPClient.swift), [ComposioClient.swift](../Sources/BrokCore/Connectors/ComposioClient.swift), [ToolCatalog.swift](../Sources/BrokCore/Connectors/ToolCatalog.swift), [BrokToolDispatcher.swift](../Sources/BrokEngines/DirectBYOK/BrokToolDispatcher.swift) and [ACP](../Sources/BrokEngines/ACP/ACPSession.swift), enforce unique names, conservative risk, profile allowlists at listing and dispatch, fenced guides, one-time permission only and uncertain-effect tracking. Derive owner intent from the trusted origin.
3. [ ] **Network and browser.** Bind OAuth state, issuer, verifier and redirect. Enforce endpoint and connection policy across providers. Authenticate browser IPC and relay hook requests, recheck turn authority, use fixed read helpers and restrict navigation. Validate every field and destination before filling credentials. Enforce site, frame, live accessibility, artifact and messaging rules.
4. [ ] **Privacy.** Validate memory citations and scope. Fence retrieved data and untrusted references, preserve scoped personal-read isolation, redact structured secrets and bound error output. Align Keychain changes with the [vault work](REMEDIATION_AND_MIGRATION_PLAN.md).

**CP3 passes when** fixture runs through native, direct and ACP entry points agree on tool identity and approval. Literal argument text stays literal, denied requests cause zero effects, offline import makes zero network requests, and synthetic secrets and cross-scope records never appear in captured outputs. Disable any connector that cannot meet its policy.

## Phase 4. Execution and storage

**H10–H16 · H18 · M6–M7 · M10 · M12–M13 · M16–M18 · M19b · L1 · L6–L9 · L11 · L12d–e,i**

1. [ ] Constrain VM, adapter, helper and temporary file operations to approved roots. Validate identifiers, use private permissions at creation, seal staged homes and isolate Git settings, hooks and filters in snapshots and worktrees. Cover [VirtualMachineProviders.swift](../Sources/BrokProviders/Computer/VirtualMachineProviders.swift), [DeviceAdapterBridge.swift](../Sources/BrokMac/DeviceAdapterBridge.swift), [GitTurnSnapshots.swift](../Sources/BrokCore/ThreadAndTurns/GitTurnSnapshots.swift) and [brok-helper.py](../Sources/BrokMac/Computer/brok-helper.py).
2. [ ] Align [AgentFileGuard.swift](../Sources/BrokKit/Agents/AgentFileGuard.swift), [Plugins.swift](../Sources/BrokKit/Connections/Plugins.swift), [LocalComputerProviders.swift](../Sources/BrokProviders/Computer/LocalComputerProviders.swift), ACP and CLI drivers with least-privilege filesystem, process, network and environment policies. Validate provisioner clients and local model service identity. Require SSH host confirmation and a consistent approval policy. Bound proxy work and enforce TLS rules.
3. [ ] Replace broad command assumptions with explicit safe reads. Classify mixed AppleScripts conservatively and present the complete validated operation on the card. Verify Stop cancels the correct process group, including on errors. Keep local speech local.
4. [ ] Harden Brok-owned [SQLiteDatabase.swift](../Sources/BrokCore/Support/SQLiteDatabase.swift) storage and error handling. Require complete reads in [SessionHistory.swift](../Sources/BrokKit/Memory/SessionHistory.swift). Keep Apple's Messages database read-only throughout. Never change its permissions, journal mode or contents.

**CP4 passes when** integration fixtures demonstrate confinement, complete approval previews, no surviving child after Stop, no partial result on a database error and working legitimate reads. Reopen a pre-change test library and document its recovery path. Keep unsupported providers or commands unavailable.

## Phase 5. Streaming and rendering

**P1–P4 · M5 · PL3–PL5** — Implement correctness and bounds before tuning throughput. Split shared PL items with CP6 and the attributed-body work in CP7.

1. [ ] Exercise the [direct engine](../Sources/BrokEngines/DirectBYOK/) and [Mac harness](../Sources/BrokHarness/DirectHTTP/) with identical stream fixtures. Bound numeric conversions, event sizes, pending fragments and queues. Reuse ephemeral sessions within the same provider and privacy settings. Preserve redirect, cookie, cache and address restrictions and cancel only the affected task.
2. [ ] Feed bounded byte chunks through an incremental UTF-8 and SSE parser with a read cursor. Handle split characters, split CRLF, multiple data lines, tool arguments and final flushes. Apply backpressure or return an explicit error instead of dropping fragments.
3. [ ] In [ChatParts.swift](../Sources/BrokMac/ChatParts.swift), [StreamRenderScheduler.swift](../Sources/BrokMac/StreamRenderScheduler.swift) and [MessageRenderingCache.swift](../Sources/BrokMac/MessageRenderingCache.swift), batch UI updates, preserve completed blocks, bound cache work and avoid full-text scroll comparisons. Start with the proposed 15–30 Hz while streaming and flush the final render immediately.

**CP5 passes when** the same fixture split at every byte boundary yields the same text, tool arguments and final events as the unsplit input. Cancellation leaves no late UI updates. Record before/after transport and render metrics below. Revert a poorly performing optimization independently while retaining correctness and bounds.

## Phase 6. Resource use and indexing

**P5–P8 · L3 · PL1–PL8**

1. [ ] **I/O.** Adopt concurrent, bounded stdout and stderr drains, timeouts and cancellation for the [P5 callers](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#high-impact-bottlenecks) and IPC reads. Continue draining after the retention cap. Limit file and response reads at the source. Move image decoding, resizing and encoding off the main actor.
2. [ ] **Storage.** Reuse SQLite connections and statements, batch writes and cache hot formatters. In [SemanticIndex.swift](../Sources/BrokKit/Memory/SemanticIndex.swift) and [SemanticSearchService.swift](../Sources/BrokMac/SemanticSearchService.swift), introduce versioned normalized vector storage and bounded top-k search. Compare ordering to a reference corpus. Rebuild a disposable index alongside the old one, switch after validation and retain a rollback path.
3. [ ] **Idle work and packaging.** Use events or shared timers for process, key, developer server and screen monitors. Back off while inactive, suspend on sleep, bound deduplication sets and remove unnecessary synchronous startup work. Compare resource size and fidelity before changing bundled assets. Preserve license notices.

**CP6 passes when** a child exceeding pipe capacity on both streams finishes or cancels within the test timeout, memory respects configured caps, and the old index remains usable after an interrupted migration. Record search, idle, launch, attachment and bundle results. Keep the previous index or assets when the comparison fails.

### Performance scorecard

Use the same machine, build type, corpus, warm-up and sample count on both revisions. Save local traces with synthetic inputs. Record units, sample count and the agreed budget in CP0. A dash means unmeasured. Treat figures in the source report as hypotheses. For the new bridge, measure the disabled baseline first and add the enabled comparison in CP10.

| Workload | Record | Acceptance condition | Baseline / budget | Candidate |
| --- | --- | --- | --- | --- |
| P1–P3, repeated local fixture rounds with small and large streams | Connection count, first-event p50/p95 in ms, CPU ms, peak MB | Identical outputs, bounded memory and reuse for eligible rounds | — | — |
| P4, growing Markdown and a long tool response | Renders/s, p95 main-thread frame time, cache entries | Budget met, correct final layout and stable scroll position | — | — |
| P5–P6, noisy process, large file and response | Retained bytes, peak MB and cancellation ms | Output caps hold, no blocked process or full-source allocation | — | — |
| P7, fixed corpus at two sizes | Import time, index MB, query p95 and top-k agreement | Reference ranking within recorded tolerance and recovery succeeds | — | — |
| P8, equal idle windows with bridge off, awake and asleep | Wakeups/min, CPU time and child launches | No bridge activity while off or asleep. Recheck awake mode in CP10 | — | — |
| PL1–PL8, cold start, paste and packaging | Launch ms, idle MB, main-thread image work and bundle MB | Budget met and visual, accessibility and attribution checks pass | — | — |

## Phase 7. Messages admission

**[Design steps 1–2](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#step-1-settings-and-configuration) · PL3 · L12i** — Build a receive-only fixture service. Use a temporary SQLite database with a WAL. The model and sender remain disconnected.

1. [x] **Consent and settings.** Store the switch, selected chat, confirmed handle, prefix, route and file preference together in [MessagesBridge.swift](../Sources/BrokKit/Connections/MessagesBridge.swift) through GateSettings. Add the Marketplace card, setup link, search terms and menu-bar prompt in [ConnectionSettings.swift](../Sources/BrokMac/ConnectionSettings.swift), [RelaySettings.swift](../Sources/BrokMac/RelaySettings.swift) and [SettingsSearch.swift](../Sources/BrokMac/SettingsSearch.swift). Require existing Messages grants, a selected self-chat and a nonempty prefix. Unreadable settings and missing grants invalidate the consent.
2. [ ] **Read and watch.** Add `MessagesStore.messagesSince` and a `MessagesBridgeService` actor. Read ordered bounded pages for the exact chat. Handle attributed bodies without repeated allocation. Snapshot the current maximum row on first enable, re-enable and chat change. Store a cursor per chosen chat and database identity. Watch both database files, debounce around 250 ms and use a 15-second fallback only while active and awake. Reopen on replacement. Pause on ambiguous database identity or missing permissions.
3. [ ] **Admit and deduplicate.** Require the configured chat, direction, verified self identity and a complete prefix token (`@brok` by default). Reject groups, ordinary conversation, outbound `Brok › ` text and recent sent fingerprints. Validate the sender and chat before accepting `/stop`, even while a turn is active or the hourly quota is exhausted. Serialize turns per chat and persist a rolling 15-per-hour cap across restarts.
4. [ ] **Persist before dispatch.** Add a dedicated kind to [BrokCore WorkLedgerKind](../Sources/BrokCore/ThreadAndTurns/WorkLedger.swift), use the existing [BrokKit SQLite ledger](../Sources/BrokKit/Relay/WorkLedger.swift) and extend [launch recovery](../Sources/BrokMac/RelayOrchestrator+WorkLedger.swift). Use `imsg:<guid>` and a minimal payload. Commit an admitted row before advancing the cursor. Persist intentional skips. Incomplete reads or storage failures cannot advance it. Revalidate queued work on recovery. Never automatically rerun a started or uncertain effect.
5. [ ] **Stop and reset.** When the user disables the bridge, presses Stop Everything or changes chats, or a permission is lost, revoke the active turn. Invalidate pending replies and cards, stop observers and timers, drop queued bridge rows and clear bridge staging only. Ignore callbacks from a prior configuration. On explicit resume after a pause, skip messages accumulated during the pause.

**CP7 passes when** historical rows cause zero admissions, a repeated GUID across a WAL rotation or restart produces one start, and a busy read retries without loss. Verify sender, group, prefix, echo, rate, stop, sleep/wake and corrupt-settings cases. The sixteenth eligible turn in an hour is refused and the next eligible turn after expiry is accepted. Leave the watcher disconnected from live Messages.

### Phase 7 evidence

The 2026-12-20 development build has a default-off **Chat with Babbage in Messages** setup under **Marketplace → On this Mac → Messages**. Consent stores the destination and confirmed handle atomically. The setup shows Babbage’s current model. The bridge route follows Babbage’s main profile, including its thinking level. The fixture database reader checks the direct chat and its participant, starts at the current row, rejects replacement databases and records admitted GUIDs and the hourly limit in WorkLedger. The ledger records row references and omits message bodies. The watcher and receiver have no live dispatch consumer.

For a first-time macOS Automation grant, **Allow Messages Automation** requests the Messages permission directly from the bridge setup. An existing denial links to Automation settings. The permission request leaves Messages open so Brok can use the live permission state before saving consent.

Synthetic [Messages bridge tests](../Tests/BrokHarnessTests/MessagesBridgeTests.swift) exercise corrupt settings, prior history, wrong chats and handles, echo prefixes, restart deduplication, the hourly cap and stop commands. The initial isolated [file staging](../Sources/BrokKit/Connections/MessagesBridgeFiles.swift) tests cover private PDF staging, inbound image re-encoding after opt-in, wrong size, links, altered bytes and expiry. CP7 remains open for the full lifecycle and recovery checks. CP8 and CP9 still require approved dispatch, recorded delivery and attachment wiring before any live pilot.

On the working tree based on `f153e6f`, the repository package checks and all 121 Swift tests passed on ARM64 with Xcode 27.2. The `messagesBridgeRoute` app check verified that changing Babbage’s model changes the bridge route even while a different bot’s chat is selected. The separate `composerChips` check fails its effort-picker assertion on both this revision and the previous packaged build.

## Phase 8. Routing and replies

**[Design step 3](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#step-3-default-model-and-connected-tools)** — Use the real dispatch path with a fixture model, fake connectors and a recording sender.

1. [ ] Add `.messagesBridge` to [AgentHistoryRun.Initiator](../Sources/BrokKit/Agents/AgentHistory.swift) with a label and explicit approval behavior. Map the selected chat to an isolated thread with a Messages badge and stable hashed ID. Resolve [AssistantBoard.swift](../Sources/BrokMac/AssistantBoard.swift)'s `assistantEngine` for the main profile on each turn. Honor a deliberate override. If no route is available, report it locally and stop.
2. [ ] Use [Agent+Dispatch.swift](../Sources/BrokMac/Agent+Dispatch.swift) in supervised `.anywhere` mode with `byPerson: false`, project edits off and only the tool grants allowed by the app. Route through `RelayToolHost`, [TurnFrame.swift](../Sources/BrokKit/Chat/TurnFrame.swift) and [ApprovalDoor.swift](../Sources/BrokKit/Trust/ApprovalDoor.swift). Explicitly enforce bridge policy even under Allow all. A source flag alone cannot guarantee the policy. Fence incoming text and files, isolate personal reads and exclude incoming text from trusted owner memory.
3. [ ] Permit a routine reply only to the exact verified self-chat under the user's bridge consent. Treat tool-initiated sends, uploads, deletion, shell effects, payment and Vault use as separate actions requiring a fresh Mac approval or denial. Notify locally and send one generic, redacted approval notice when a card is available. Reject chat-based approval, including a prefixed “YES”. If no card can be offered, deny the action.
4. [ ] Build `MessagesBridgeSender` using the CP1 argument builder and CP6 runner with a 60-second timeout. Resolve the destination from the configured chat immediately before delivery. Redact secrets and codes **before** splitting, reserve space for `Brok › ` in every bubble and send at most three bubbles within `Connections.maxMessageText` and line limits. Leave overflow in the app. Record each outbound fingerprint and delivery state, charge the send budget and suppress automatic retries after uncertain sends.

**CP8 passes when** changing the default model changes the next fixture turn, the selected app thread and draft remain untouched, and a permitted read yields one logical reply. Denied, timed-out, stopped or stale actions produce zero tool effects. Test both native and connector paths. The fake sender sees no secret, code, redirect to another recipient or duplicate reply after a crash.

## Phase 9. Files

**[Design step 4](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#step-4-file-upload-flows)** — Build three separately testable flows. Keep inbound attachments off until the user opts in.

1. [ ] **Stage for the next turn.** Add `MessagesBridgeFiles.swift` and a queue scoped to the selected chat. Provide a chip action in [BrokSurface.swift](../Sources/BrokMac/BrokSurface.swift). Use a bridge-only `0700` folder under the attachment root and `0600` files, bounded regular reads, type and signature checks and off-main image re-encoding. Store a digest, bind to one admitted turn, expire unused files after one hour and purge on disable. Convert documents and pictures into `BrokAttachment` entries for `DispatchTarget.attached`. Preserve [TurnAttachments.swift](../Sources/BrokKit/Chat/TurnAttachments.swift) per-turn isolation and [PageUpload.swift](../Sources/BrokMac/PageUpload.swift) digest checks before and after approval.
2. [ ] **Send from Brok Bot.** Offer a separate “Send to Messages” action and `messages_send_file` tool. Accept opaque staged IDs only. Bind the Mac card to exact bytes, destination and caption, recheck the digest and chat at send time, enforce the send cap and use the same bounded sender. No arbitrary paths, implicit recipient changes or automatic file fallback for long text.
3. [ ] **Receive from Messages.** Only join attachment metadata after opt-in and admission. Resolve beneath the user's Messages Attachments directory with no symlink traversal. Validate actual length as well as declared length with [SafeFileRead.swift](../Sources/BrokKitSupport/SafeFileRead.swift), [FileKinds.swift](../Sources/BrokKit/Core/FileKinds.swift) and `TurnAttachments.limit(forName:)`. Reject executables and active web formats. Reuse the staging checks and fence extracted text. Keep the original Messages file untouched.

**CP9 passes when** synthetic PDF and image fixtures work in all three directions. Upload and file send each require a separate Mac decision. Changed bytes, wrong chat, expired IDs, out-of-root files, oversize data and revoked consent cause zero transfers. Confirm turn cleanup, restart cleanup and no access to an unrelated composer's attachments.

## Phase 10. macOS pilot and release

**[Manual QA from the report](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md#step-5-verification-and-test-plan)** — Use a private signed build and a consenting tester's self-chat with synthetic content. Enable one capability at a time. Run the supported macOS matrix and record the OS build, app revision, result and redacted evidence for each row.

| Step | Exercise | Pass condition |
| --- | --- | --- |
| 1. Fresh install and upgrade | Open Settings without Full Disk Access or Automation. Decline and later grant each. | Both switches start off. Guidance is actionable. No historical replies, repeated prompts or hidden grants. |
| 2. Text only | Enable one self-chat. Send an ordinary message, then `@brok` with a harmless question. Change default model and repeat. | Only prefixed turns run. One reply per question, matching model and thread, no echo. |
| 3. Tools and cards | Use a permitted test calendar read. Request a draft send with a test double. Type “yes” in Messages, then decline in Brok. | Only granted data appears. One generic card notice. No send on chat text, decline or timeout. Approve a harmless simulated action once and verify one effect. |
| 4. File flows | Stage a PDF and image, exercise a local upload fixture, explicitly send a test file to self and opt into receiving one. | Correct bytes and recipient, each required card shown, inbound blocked before opt-in and staging cleared after use. |
| 5. Lifecycle | Close the window with menu-bar mode on, sleep, wake, rotate the fixture WAL, restart and revoke access. | No duplicate work or idle polling during sleep. Permission loss stops processing and explains recovery. |
| 6. Emergency stop | Use `/stop` mid-turn. Repeat with Stop Everything and the master switch during a pending card and send. | No new effects after revocation. In-flight sends with unknown outcomes are recorded and never retried automatically. Queue and staging clear on shutdown. |
| 7. Rollback | Rehearse the procedure below and re-enable deliberately. | Existing non-bridge chats and schedules still work. No old request is replayed. |

**Rollback procedure**

1. [ ] Turn off the bridge, revoke its turn and card authority, stop the watcher and sender, cancel queued work and remove only bridge-owned temporary files. Confirm no late callback can resume the turn.
2. [ ] Preserve minimal deduplication and uncertain-delivery records. Do not resend or claim to recall a message already handed to Messages. Leave Apple's database and the user's own attachments untouched.
3. [ ] If necessary restore the last verified compatible signed build and test its library migration. Keep the bridge off, reopen the failed checkpoint, record the cause and rerun affected checks before another pilot.

**CP10 passes when** all pilot rows and the rollback rehearsal pass, CP0–CP9 remain green, the scorecard includes awake and sleeping bridge results, and the signed candidate passes release verification. Record the release decision in the checkpoint log. Ship default-off. Any wrong recipient, duplicate effect, disclosure of a test secret or failure to stop blocks rollout.

### Follow-up options after the self-chat pilot

- [ ] **One dedicated conversation.** Bind the selected chat GUID to exact normalized handles and explicit recipient-specific data permissions. Require a Mac decision before sharing personal results. Pass when a changed participant, a group or a different chat cannot receive the original thread's replies or files.
- [ ] **Optional “Send to Brok Bot” App Intent.** Accept an explicit user handoff without background monitoring. Pass when the flow works with Full Disk Access denied, never opens the Messages database and still honors the same tool approval rules.

## Verification commands

Run from the repository root. The first block follows [CI](../.github/workflows/ci.yml) and adds existing suites from the [assistant check registry](../Sources/BrokMac/AssistantCoreChecks.swift). Confirm every selected suite printed its name. Register new bridge checks before counting them as evidence.

```sh
python3 scripts/verify_package.py
swift build --build-tests
swift test --parallel
bin_path="$(swift build --show-bin-path)"
BROK_ONLY=approvalDoor,turnFrame,connectionStates,ledger,noQueue "$bin_path/Brok Bot" --verify-assistant-core
```

| Test layer | Where to add evidence |
| --- | --- |
| Core contracts | [BrokCoreTests](../Tests/BrokCoreTests/) for policy, ledger transitions, redaction, memory and update parsing |
| Transport and tools | [BrokEnginesTests](../Tests/BrokEnginesTests/) for stream chunking, cancellation and ACP permission results |
| App-independent bridge logic | [BrokHarnessTests](../Tests/BrokHarnessTests/) for BrokKit admission, parser, ledger persistence, turn staging and fake clocks |
| Native adapters | [BrokIntegrationTests](../Tests/BrokIntegrationTests/) for BrokProviders, process arguments and fake transports |
| Mac orchestration | [AssistantCoreChecks](../Sources/BrokMac/AssistantCoreChecks.swift) for BrokMac-only routing, card and lifecycle fixtures. Reserve real permissions and Messages delivery for CP10. |

For CP2 and release candidates, run the packaging checks as well. Record signing, notarization and updater acceptance separately.

```sh
./scripts/build.sh
python3 scripts/verify_package.py --app dist/Brok.app
```

## Evidence template

Copy this into the private work log for each change. Link it from the [checkpoint log](#checkpoint-log). Keep raw chats, real recipient identifiers, credentials and personal paths out of evidence.

```text
Checkpoint and finding IDs
Owner / reviewer / date
Tested revision / macOS / Xcode / build type
Expected behavior and fixture
Command or manual step / actual result
Baseline / budget / candidate (where applicable)
Disposition / remaining blocker / next action and owner
Rollback result / private evidence link
```
