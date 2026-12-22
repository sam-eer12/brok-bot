# Brok Bot — Technical Architecture & Implementation Plan

This document specifies the end-to-end engineering architecture, source-mapping from `Serein-Bot/` and `nod/`, SQLite schemas, Swift protocols, and ordered build phases to ship **Brok Bot** as a pure-Swift native macOS application with open extension seams for a future **24/7 Cloud Agent & Cloud Browser**.

---

## 1. High-Level System Architecture

```mermaid
flowchart TD
  subgraph UI["BrokMac (AppKit + SwiftUI Native macOS App)"]
    MainWin["Main Window: Brok Chat · Custom Agents · Teams · Swarm Board"]
    QuickBar["⌘E Global Quick Bar & Metal Voice Pill (CTranscribe + AVSpeechSynthesizer)"]
    Cards["Thinking Trail · Approval & Takeover Cards · Sandboxed Artifact Viewer"]
    Stage["BrokStageView (Native SwiftUI Canvas + SVG/PNG BrokAssets)"]
  end

  UI -->|"Seam 1: RuntimeBackendPort (AsyncStream + Commands)"| LocalRT["LocalSwiftRuntime (v1 In-Process)"]
  UI -.->|"v2 Cloud Seam (HTTPS + WSS/SSE)"| RemoteRT["RemoteCloudRuntime (Future 24/7 Cloud Daemon)"]

  subgraph Core["BrokCore (Pure Foundation + SQLite3 + Security/Keychain)"]
    Coordinator["Turn Coordinator & Lease Fence (withTurnLock)"]
    Swarm["Multi-Agent Registry · Teams · Swarm Board Bus"]
    Memory["5-Area Scoped Memory Tree + Curator + FTS5 Evidence Recall"]
    Skills["Trusted Skills Library + Learned Procedural Skills"]
    Trust["Smart Trust Gate · Autonomy Dial · SecretVault Fencing"]
    Sched["BrokScheduler (Cron · Timers · Watches · Proactivity Observer)"]
    Connectors["MCP OAuth 2.1 · BYO Composio · macOS Mail/Calendar/Reminders/iMessage"]
    DB[("SQLite3 Stores<br/>work.sqlite · memory.sqlite<br/>usage.sqlite · semantic.sqlite")]
  end

  LocalRT --> Core

  subgraph Engines["BrokEngines (Pure Swift Model & ACP Execution Layer)"]
    Direct["BrokDirectEngine (Native Swift BYOK SSE + Tool Loop)<br/>OpenAI Chat/Responses · Native Anthropic /v1/messages · 40+ Providers"]
    OpenCode["OpenCodeDriver (opencode acp + OPENCODE_CONFIG_CONTENT)"]
    AGY["AntigravityDriver (agy acp --stdio --sandbox + Session DB)"]
  end

  Core --> Engines

  subgraph Compute["Seam 2: ComputerProviderPort & BrowserProviderPort"]
    WebKitMCP["BrokBrowserMCP + Native WebKit PageAX (Local Mac)"]
    LocalComp["Apple Virtualization.framework Linux/macOS VM · Docker · Host Mac AX"]
    CloudComp["Cloud Providers: E2B · Daytona · SSH · Remote CDP / Browserbase (v1 Seam / v2 Cloud)"]
  end

  Engines --> Compute
  Core --> Compute
```

---

## 2. Repository & Swift Package Layout

The root of `brok-bot` becomes a clean Swift Package (`Package.swift`, `swift-tools-version: 5.9`, `.macOS(.v14)`). The temporary reference clones (`nod/` and `Serein-Bot/`) remain in `.gitignore` during porting and can be removed once all phases are verified.

```text
brok-bot/
├── Package.swift
├── VERSION
├── LICENSE                          # Apache-2.0
├── NOTICE                           # Combined Apache-2.0 (Nod) + MIT (Serein) attributions
├── README.md
├── docs/
│   ├── PRD.md
│   ├── IMPLEMENTATION_PLAN.md
│   ├── ASSET_SPEC.md
│   └── THIRD_PARTY_NOTICES.md
├── Sources/
│   ├── BrokCore/                    # Pure Swift domain, storage, memory, trust, connectors, cloud protocols
│   │   ├── RuntimePorts/            # Seam 1 & Seam 2 protocols (RuntimeBackendPort, BrowserProviderPort, ComputerProviderPort)
│   │   ├── ThreadAndTurns/          # Turn lease fencing, fence_token, task sessions, undo git refs
│   │   ├── AgentsAndSwarm/          # Primary "Brok" profile + custom agents, teams, SwarmBoard message bus
│   │   ├── MemoryAndContext/        # Nod 5-area tree + Serein scopes, Curator, Evidence retrieval, FTS5 history_search
│   │   ├── Skills/                  # Bundled skills + Nod learned procedural skills curator
│   │   ├── ModelsAndUsage/          # 40+ BYOK ProviderTable, effort clamping, backup chains, idempotent usage.sqlite ledger
│   │   ├── TrustAndVault/           # AutonomyDial (Smart Trust default), action-bound approvals, SecretVault, untrusted fencing
│   │   ├── Connectors/              # NativeConnections (Mail/Cal/Reminders/iMessage), PluginOAuth MCP, BYO Composio, 150-tool budget
│   │   └── Scheduling/              # Cron/routines, watches, sleep/wake recovery, Nod proactivity observer
│   ├── BrokEngines/                 # Execution drivers
│   │   ├── DirectBYOK/              # OpenAIWire (/chat/completions & /responses) + AnthropicWire (/v1/messages) + ToolDispatcher
│   │   └── ACP/                     # Shared ACPSession + OpenCodeDriver + AntigravityDriver (agy acp)
│   ├── BrokMac/                     # Main macOS application target (AppKit + SwiftUI)
│   │   ├── App/                     # AppDelegate, WindowChrome, MenuBar, Sparkle Updates, Global ⌘E Hotkey
│   │   ├── Views/                   # BrokChat, SwarmBoardView, TaskShelf, TodayView, Automations, Memory, Usage, Settings
│   │   ├── Stage/                   # BrokStageView (Native SwiftUI animated states replacing RelayAvatarEngine)
│   │   ├── Browser/                 # WebKit PageAX host, TakeoverCards, PrivateVaultSignIn
│   │   ├── Computer/                # VirtualMachineComputer, LocalDocker, HostMacAccessibility
│   │   ├── Voice/                   # VoicePillPanel, CTranscribe Metal STT, AVSpeechSynthesizer TTS
│   │   └── Resources/               # BrokAssets (Icons, Wallpapers, AgentStates, Fonts, PageKit JS, Bundled Skills)
│   ├── BrokBrowserMCP/              # `brok-browser-mcp` stdio MCP bridge for OpenCode & Antigravity ACP turns
│   ├── BrokProcessHost/             # `brok-process-host` sandboxed child process supervisor
│   ├── BrokMacGuest/                # `brok-mac-guest` Virtualization.framework guest helper
│   └── BrokMacProvision/            # `brok-mac-provisioner` macOS VM provisioner
├── Tests/
│   ├── BrokCoreTests/               # Turn lock, memory curator, FTS5 recall, trust gate, usage ledger, cloud port mocks
│   ├── BrokEnginesTests/            # OpenAI/Anthropic SSE stream parsers, tool loop, OpenCode & Antigravity ACP framing
│   └── BrokIntegrationTests/        # End-to-end smoke & package verification checks
└── scripts/
    ├── build.sh                     # Universal/arch macOS .app + .dmg/.zip bundler & codesign
    └── verify_package.py            # Bundle integrity, entitlements, notice & asset verification
```

---

### 2.1 As built: the Serein app shell fork

The macOS app is a rebranded fork of Serein's complete interface (onboarding, home, chat, assistants,
teams, Swarm Board, menus, settings, browser and computer use). Its own core and harness runner came
with it, beside Brok's core:

| Target | Origin | Role |
| :--- | :--- | :--- |
| `BrokMac` (`Brok` executable) | `Serein-Bot/Sources/Serein` | The whole app UI. |
| `BrokKit` | `SereinCore` | The app's shell core: threads, assistants, teams, connections, approvals. |
| `BrokHarness` | `SereinEngines` | Runs turns: `Engines`, ACP sessions, Brok Native sessions. Links `BrokCore` + `BrokEngines`. |
| `BrokBrowserMCP`, `BrokProcessHost`, `BrokAgent`, `BrokMacGuest`, `BrokMacProvision` | Serein helpers | `brok-*` helper binaries the app launches. |
| `BrokCore`, `BrokEngines` | Brok | Brok's own domain layer and BYOK wires (unchanged). |
| `BrokProviders` | old `BrokUI` services | Seam 2 local providers; the old SwiftUI views were removed. |

Engines offered (`HarnessDriver.allCases`): **Brok Native** (in-process BYOK: OpenAI-compatible
`DirectHTTPSession`, and `AnthropicDirectSession` built on `BrokEngines.AnthropicWire`), **OpenCode**
(`opencode acp`) and **Antigravity** (`agy acp --stdio --sandbox --disable-telemetry`). The legacy
Claude Code, Codex, Cursor, Gemini, Grok and Pi drivers are no longer registered or offered; their
source and the debug self-checks that exercise them remain until a follow-up removes them. New
installs default to Smart Trust (`ApprovalLevel.riskyOnly`).

---

## 3. Source Mapping Matrix (`Serein-Bot` + `nod` -> `BrokBot`)

| Subsystem | Serein Source (`Serein-Bot/Sources/...`) | Nod Design / Logic Ported (`nod/src/...`) | Action in Brok Bot |
| :--- | :--- | :--- | :--- |
| **App Shell & Chrome** | `Serein/main.swift`, `WindowChrome.swift`, `Theme.swift`, `TodayView.swift` | — | Fork & rebrand `Serein*` -> `Brok*`; retain Grok-style dark/light `ThemeTokens` & `Geist` fonts. |
| **Avatar & Visual Assets** | `RelayAvatarEngine` (`Avatar/avatar.bundle.js`), `Wallpapers/*.mp4`, `serein-*.svg` | — | **Delete** Three.js WKWebView & MP4 players; replace with `BrokStageView.swift` + SVG/PNG `BrokAssets` (see `docs/ASSET_SPEC.md`). |
| **BYOK Native Engine** | `SereinEngines/DirectHTTP/DirectHTTPSession.swift`, `DirectHTTPTools.swift`, `SereinCore/ProviderTable.swift` | `shared/models.ts`, `server/models.ts`, `runtime/index.ts` | Promote to **Primary Engine** (`BrokDirectEngine`); add native **Anthropic `/v1/messages` SSE wire**, expand `ProviderTable` to all 40+ Nod providers, add backup model chains, helper model slot, and effort clamping. |
| **Coding CLI Harnesses** | `SereinEngines/Drivers/ACPSession.swift`, `OpenCodeDriver.swift`, `SereinCore/ExternalSessions.swift` | — | **Keep** `ACPSession` + `OpenCodeDriver`; **Build** active `AntigravityDriver` (`agy acp --stdio --sandbox`); **Delete** `ClaudeDriver`, `CodexDriver`, `CursorDriver`, `GeminiDriver`, `GrokDriver`, `PiDriver`, `CodexExec`. |
| **Multi-Agent & Swarm** | `AssistantTeams.swift`, `AssistantLifecycle.swift`, `SwarmBoard.swift`, `SwarmBoardView.swift` | `server/tasks.ts`, `server/thread.ts` (primary coordinator + task sessions) | Seed **"Brok"** as the default primary coordinator assistant while keeping full user-created multi-agent teams, inter-bot `@mention`/handoffs, and Swarm Board. |
| **Turn Locking & Cost Ledger** | `WorkLedger.swift`, `UsageLedger.swift`, `StopLadder.swift` | `server/locks.ts` (`withTurnLock` + `fence_token`), `model_usage` ledger | Upgrade `WorkLedger` with monotonic `fence_token` write-fencing on Stop/expiry, and enforce Nod's idempotent `usage.sqlite` (`request_id` deduped, child runs never double-counted). |
| **Memory & Context** | `MemoryModel.swift`, `MemoryStore.swift` (scopes: `person`, `team`, `assistant`) | `server/memory.ts`, `memory-tree.ts`, `memory-learning.ts`, `memory-recall.ts`, `history.ts` | Merge Serein's 3-tier multi-agent scoping with Nod's **5-area taxonomy** (`about`, `preferences`, `people`, `routines`, `lessons`), separate **Memory Curator** model pass (no direct agent writes), 1s-bounded pre-turn evidence selection, and SQLite FTS5 `history_search`. |
| **Skills Library** | `TaskSkill.swift`, `SkillOffer.swift`, `Serein/Skills/` | `runtime/skills/`, `server/procedure-curator.ts` | Bundle core trusted skills + port Nod's **Learned Procedural Skills** (post-task PII-free procedure extraction stored alongside memory). |
| **Connectors & Tools** | `ConnectorCatalog.swift`, `PluginOAuth.swift`, `MCPConnections.swift`, `NativeConnections.swift`, `ConnectFlow.swift` | `runtime/tools.ts`, `runtime/time-context.ts`, `server/discovered-connections.ts` | Keep macOS Mail/Calendar/Reminders/iMessage + MCP OAuth 2.1 + BYO Composio; port Nod's **150-tool prompt cap + lazy `brok_find_tools`/`brok_call_tool` + server guide injection** and **UTC-to-local timezone annotation** (up to 32 timestamps per result). |
| **Trust, Approvals & Vault** | `ApprovalGate.swift`, `AutonomyDial.swift`, `SecretVault.swift`, `PasswordCapture.js` | `server/trust.ts`, `server/approvals.ts`, `server/vault.ts`, `shared/untrusted.ts` | Default `AutonomyDial` to **Smart Trust**; enforce action+args bound confirmations, no auto-retry after side-effect start, `<untrusted_data>` wrapping on external reads, and host-only Vault credential fill. |
| **Scheduling & Proactivity** | `RoutineRules.swift`, `RelaySchedule.swift`, `ScheduleGuard.swift` | `server/schedules.ts`, `server/proactivity.ts`, `server/awake.ts` | Combine Serein's routines/watches UI & sleep-miss recovery with Nod's **Proactivity Observer** (periodic read-only source polling that spawns separate Trust-gated task drafts) and `IOPMAssertion` keep-awake when plugged in. |
| **Browser & Computer Use** | `BrowserMCP`, `PageAX`, `VirtualMachineComputer.swift`, `HostedComputer.swift`, `MacGuest` | `runtime/browser-run.ts`, `server/computer-use.ts`, `server/local-files.ts` | Keep Serein's native WebKit `PageAX` + `BrokBrowserMCP` + Apple `Virtualization.framework` Linux/macOS VMs + Docker + Host AX; formalize behind `BrowserProviderPort` & `ComputerProviderPort`. |
| **Voice** | `CTranscribe`, `VoicePillPanel.swift`, `CallVoice.swift`, `Talking.swift` | — | Keep 100% local Metal `transcribe.cpp` STT + macOS `AVSpeechSynthesizer` TTS ($0 cost). |
| **Telemetry & Vendor Ties** | Sparkle feed (`serein.pro`) | PostHog (`analytics.ts`), `n8n` feedback/proxy/onboarding email | **Delete all telemetry/analytics/vendor proxies**; point Sparkle `SUFeedURL` to `sam-eer12/brok-bot` GitHub Releases. |

---

## 4. Deep-Dive Subsystem Specifications

### 4.1 Pure-Swift Multi-Wire BYOK Engine (`BrokEngines/DirectBYOK`)

Serein's existing `DirectHTTPSession.swift` only handles OpenAI `/chat/completions` and `/responses`, previously offloading Anthropic models to Claude Code CLI. `BrokDirectEngine` upgrades this into a standalone, multi-protocol Swift actor:

1. **Wire Protocols (`ProviderWire`):**
   - `.openaiChat` & `.openaiResponses`: Covers OpenAI, xAI Grok (`https://api.x.ai/v1`), Google Gemini OpenAI-compat, OpenRouter, Groq, DeepSeek, Mistral, Together, Cerebras, Fireworks, Perplexity, Qwen, Moonshot, MiniMax, Zhipu, Ollama (`127.0.0.1:11434`), LM Studio (`127.0.0.1:1234`), and custom gateways.
   - `.anthropicMessages`: Native Swift client for `POST /v1/messages` (`anthropic-version: 2023-06-01`):
     - Parses Anthropic SSE events (`message_start`, `content_block_start`, `content_block_delta` for `text_delta`, `thinking_delta`, `signature_delta`, and `input_json_delta`, `message_delta`, `message_stop`).
     - Preserves `thinking` + `signature` blocks across multi-round tool calls when extended thinking is active.
     - Emits automatic `cache_control: {"type": "ephemeral"}` breakpoints on the stable system prompt and tool definitions to cut input token costs by up to 90%.
2. **Effort & Capability Clamping (from `nod/src/shared/models.ts`):**
   - Maps unified `ModelEffort` (`off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`) to provider-specific parameters (`reasoning_effort` for OpenAI/xAI/Groq/OpenRouter, `thinking: {type: "enabled", budget_tokens: N}` for Anthropic, boolean/level thinking for Ollama).
   - Automatically degrades unsupported saved effort settings to `lightestEffort` or `checkEffort` without failing the turn.
3. **Pre-Commit Bounded Retry & Backup Failover:**
   - Automatic retry (max 3 attempts with `Retry-After` / `1s, 3s, 8s` backoff on HTTP 429 / 5xx) or failover to user-configured **Backup Models** runs **only** on round 0 before any side-effecting tool, approval card, or visible commit has started.
4. **In-Process & Socket Tool Dispatcher:**
   - Instead of requiring every `DirectHTTP` turn to go through an external process socket, `BrokToolDispatcher` executes `BrokCore` tools (memory, history search, schedules, subagent spawn, swarm board post, MCP calls, native macOS Mail/Calendar/Reminders/iMessage, local file grants) directly in-process under `TurnFence`, and routes browser/VM actions through `BrowserProviderPort` / `ComputerProviderPort`.

---

### 4.2 OpenCode ACP & Antigravity CLI ACP Drivers (`BrokEngines/ACP`)

Both external coding harnesses share Serein's battle-tested JSON-RPC stdio `ACPSession.swift` + `BrokProcessHost` sandbox wrapper:

1. **`OpenCodeDriver` (`opencode acp`):**
   - Injects user's connected BYOK providers dynamically via `OPENCODE_CONFIG_CONTENT` (keys passed only in memory environment for the authorized provider, `.env` reads denied by permission rules, project external skills/hooks isolated via `OPENCODE_PURE=1` unless user explicitly enables project-config mode).
   - Attaches `brok-browser-mcp` so background OpenCode turns can drive Brok's native WebKit browser tabs under `ApprovalGate`.
2. **`AntigravityDriver` (`agy acp` — New Active Driver):**
   - Probes `/Users/<user>/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, and `/Applications/Antigravity.app/...`.
   - Launches `agy acp --stdio --sandbox --disable-telemetry` with `--add-dir <granted-workspace>` under `LaunchContract` file guards.
   - Negotiates ACP session capabilities (`model`, `effort`, `mode`), wires `brok-browser-mcp` as an MCP tool provider, and retains Serein's read-only watcher on `~/.gemini/antigravity/conversation_summaries.db` so external Antigravity IDE/CLI sessions also surface live in Brok's Projects & Activity shelf.

---

### 4.3 Unified Memory, Context & Learned Skills (`BrokCore/MemoryAndContext`)

We unify Serein's multi-agent SQLite store with Nod's 5-area curated memory architecture in `~/Library/Application Support/Brok/Library/memory/memory.sqlite`:

```sql
CREATE TABLE memory_entries (
  id TEXT PRIMARY KEY,
  scope_kind TEXT NOT NULL CHECK (scope_kind IN ('person', 'team', 'assistant')),
  scope_id TEXT NOT NULL DEFAULT '',           -- '' for person, team_id or assistant_id otherwise
  area TEXT NOT NULL CHECK (area IN ('about', 'preferences', 'people', 'routines', 'lessons')),
  slug TEXT NOT NULL,                          -- e.g. 'work-timezone', 'email-signoff'
  abstract TEXT,                               -- optional 1-line summary
  body TEXT NOT NULL CHECK (length(body) <= 4000),
  status TEXT NOT NULL CHECK (status IN ('confirmed', 'tentative', 'archived')),
  provenance_source TEXT NOT NULL,             -- 'person', 'mail_style', 'imported', 'migrated'
  provenance_ref TEXT,                         -- verified owner message_id or host
  provenance_app TEXT,                         -- connector app_id (gated if app disconnected)
  support_quote TEXT CHECK (length(support_quote) <= 400),
  evidence_count INTEGER NOT NULL DEFAULT 1,
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL,
  archived_at_ms INTEGER,
  UNIQUE(scope_kind, scope_id, area, slug, archived_at_ms)
);

CREATE VIRTUAL TABLE memory_fts USING fts5(area, slug, abstract, body, content='memory_entries', content_rowid='rowid');

CREATE TABLE learned_skills (
  id TEXT PRIMARY KEY,
  scope_kind TEXT NOT NULL,
  scope_id TEXT NOT NULL DEFAULT '',
  slug TEXT NOT NULL,
  title TEXT NOT NULL,
  triggers_json TEXT NOT NULL,
  markdown_steps TEXT NOT NULL,                -- PII-scrubbed procedural markdown
  created_at_ms INTEGER NOT NULL,
  updated_at_ms INTEGER NOT NULL
);
```

- **Read Path:**
  - Every turn prompt receives the **L0 Index** of eligible active entries (`person` + agent's `team` + agent's `assistant` scope, excluding entries gated by a disconnected `provenance_app`), formatted as `area/slug: body` (with `(tentative)` suffix where applicable).
  - **Pre-turn Evidence Packet (`EvidenceSelector`):** Runs in parallel with turn startup under a hard **1,000 ms deadline** using the configured fast Helper Model (falling back immediately to SQLite FTS5 lexical matching on `memory_fts` + `messages_fts` if the deadline expires or no helper model is set). Tracks delivered `(entry_id, updated_at_ms)` and `message_id` per session so resumed turns never re-send unchanged evidence.
- **Write Path (`memory_learn` -> `MemoryCurator`):**
  - Agents have `memory_read`, `memory_find`, `memory_learn(message_ids)`, and `history_search(query, from, to, around, cursor)`—**never** `memory_write`.
  - `MemoryCurator` loads only verified `role == 'user'` messages from `work.sqlite`, invokes the Helper/Primary model with a strict JSON Schema output, rejects any proposed note that fails to cite a real supplied owner message ID, and upserts into `memory_entries`.
  - Background hourly maintenance consolidates duplicates and moves superseded notes to `status = 'archived'` (reversible in **Settings → Memory**).

---

### 4.4 Turn Fencing, Multi-Agent Swarm & Cost Ledger (`work.sqlite` & `usage.sqlite`)

1. **Monotonic Turn Lease (`TurnFence`):**
   - Every turn acquires a lease row in `work.sqlite` with an incrementing `fence_token`.
   - Every state mutation (message append, tool side-effect commit, memory curation trigger, schedule creation, swarm post) calls `withTurnLock(turnID, fenceToken)`.
   - Pressing **Stop** (or `⌘.` / Stop Everything) increments the fence, cancels the Swift `Task`, drops open `LocalSocket.Hold` approval waiters, and runs `StopLadder` (`SIGINT` -> `SIGTERM` -> `SIGKILL`) on any active ACP/VM child process.
2. **Primary "Brok" + Multi-Agent Swarm Coordination:**
   - First boot seeds the primary **Brok** profile (`id = "brok-main"`, `isPrimary = true`).
   - Brok can spawn lightweight background **Task Sessions** (Nod style: independent transcript & browser tab, reporting milestones and approvals back into Brok's main thread) OR orchestrate multi-agent **Swarms** on the **Swarm Board** (Serein style: multiple named custom agents/teams working concurrently across isolated git worktrees `SwarmWorktree.swift`, communicating via structured board `@mention` events and handoffs).
3. **Single Cost Ledger (`usage.sqlite`):**
   - Table `model_usage(request_id TEXT PRIMARY KEY, owner_scope TEXT, agent_id TEXT, thread_id TEXT, turn_id TEXT, run_id TEXT, parent_run_id TEXT, purpose TEXT, provider TEXT, model TEXT, input_tokens INT, output_tokens INT, cached_tokens INT, cost_usd REAL, recorded_at_ms INT)`.
   - Idempotent on `request_id`; parent runs never sum child costs into their own row; survives thread resets (`turn_id` nullable on reset).

---

### 4.5 Dual-Seam Cloud 24/7 Extension Architecture (`BrokCore/RuntimePorts`)

To guarantee future **24/7 Cloud Agent & Cloud Browser** integration requires zero architectural surgery, Phase 1 introduces these exact Swift protocols in `BrokCore`:

```swift
// SEAM 1: Decouples macOS UI from where the orchestrator lives (In-Process Mac vs. 24/7 Cloud Server)
public protocol RuntimeBackendPort: Sendable {
  var kind: RuntimeLocationKind { get } // .localMac | .remoteCloud(URL)
  func events(for filter: EventSubscription) -> AsyncThrowingStream<RuntimeWireEvent, Error>
  func submitTurn(_ submission: TurnSubmission) async throws -> TurnReceipt
  func steerTurn(turnID: String, text: String) async throws -> SteerOutcome
  func stopTurn(turnID: String) async throws
  func resolveApproval(approvalID: String, decision: ApprovalDecision) async throws
  func listAgentsAndTeams() async throws -> AgentWorkspaceSnapshot
  func mutateSchedule(_ mutation: ScheduleMutation) async throws
}

// SEAM 2A: Decouples Browser automation from local WebKit vs. 24/7 Cloud Browser (CDP / Browserbase / Steel / Container)
public protocol BrowserProviderPort: Sendable {
  var id: String { get }
  var supportsInteractiveTakeover: Bool { get } // Local WebKit = true; Cloud Browser = live stream URL / VNC takeover
  func openSession(scope: BrowserSessionScope) async throws -> BrowserSessionHandle
  func execute(action: BrowserToolAction, in session: BrowserSessionHandle) async throws -> UntrustedToolOutput
  func closeSession(_ session: BrowserSessionHandle) async throws
}

// SEAM 2B: Decouples Computer execution from local Apple Virtualization VM / Mac Host vs. Cloud VMs (E2B / Daytona / SSH)
public protocol ComputerProviderPort: Sendable {
  var place: ComputerPlace { get } // .builtInLinuxVM, .macOSVM, .docker, .hostMac, .e2b, .daytona, .sshRemote
  var capabilities: ComputerCapabilities { get }
  func ensureStarted(for agentID: String) async throws -> ComputerHandle
  func runCommand(_ command: SandboxedCommand, on handle: ComputerHandle) async throws -> UntrustedToolOutput
  func pause(_ handle: ComputerHandle) async throws
  func resetToCheckpoint(_ handle: ComputerHandle) async throws
}
```

- **How v2 Cloud plugs in later:**
  1. **Cloud Compute/Browser from Local Mac:** Implementing `RemoteCDPBrowserProvider` (WebSocket CDP/MCP to Browserbase, Steel, or a Docker Chromium container) and activating Serein's existing `E2B` / `Daytona` / `SSH` definitions in `HostedComputer.swift` lets a local Mac offload heavy tasks immediately.
  2. **Full 24/7 Cloud Daemon:** Wrapping `BrokCore` + `BrokEngines` in a lightweight Swift Hummingbird/Vapor HTTP+WSS daemon on Linux (since `BrokCore` and `BrokEngines` have **zero AppKit/SwiftUI imports**!)—or connecting `RemoteCloudRuntime` to any cloud server implementing the JSON event contract—unlocks lid-closed 24/7 crons, watches, and remote phone channels (Telegram/WhatsApp) while the native Mac app acts as a live cockpit.

---

## 5. Phased Implementation Roadmap

For follow-up work on the shipped app, use the [security, performance and macOS Messages checkpoint log](SECURITY_PERFORMANCE_MESSAGES_PLAN.md#checkpoint-log). It has its own phase numbers and release criteria. The [supplied audit and integration design](SECURITY_PERFORMANCE_MESSAGES_AUDIT.md) records the findings and proposed behavior behind those checkpoints.

### Phase 0: Repository Bootstrap, Rebranding & Pruning (Foundation)
1. Initialize `Package.swift` at the repository root defining `BrokCore`, `BrokEngines`, `BrokMac`, `BrokBrowserMCP`, `BrokProcessHost`, `BrokMacGuest`, and `BrokMacProvision` (targeting `.macOS(.v14)`).
2. Migrate core Swift foundations from `Serein-Bot/Sources/` into `Sources/Brok*`, performing clean namespace & bundle identifier rebranding (`Serein` -> `Brok`, `com.brokbot.mac`, `~/Library/Application Support/Brok/Library`, git snapshot refs `refs/brok/turns/`).
3. **Prune unwanted engines, assets & telemetry:**
   - Remove `ClaudeDriver`, `CodexDriver`, `CursorDriver`, `GeminiDriver`, `GrokDriver`, `PiDriver`, `CodexExec`, and CLI-specific onboarding screens.
   - Remove `Avatar/avatar.bundle.js`, `RelayAvatarEngine`, `RelayAvatarCostChecks`, and `.mp4` wallpapers.
   - Remove any Serein vendor update URLs; update `NOTICE` and `docs/THIRD_PARTY_NOTICES.md` combining Apache-2.0 (`nod`) and MIT (`Serein-Bot`) notices.
4. **Exit Gate:** `swift build` compiles cleanly with placeholder vector `BrokStageView` and zero Electron/Node/WebGL avatar dependencies.

### Phase 1: Dual-Seam Protocols & Pure-Swift Multi-Wire BYOK Engine
1. Define `RuntimeBackendPort`, `BrowserProviderPort`, `ComputerProviderPort`, and `ChannelTransportPort` (future cloud seam) inside `BrokCore/RuntimePorts/`.
2. Implement `LocalSwiftRuntime` conforming to `RuntimeBackendPort` with Nod's `TurnFence` (`withTurnLock` + monotonic `fence_token`).
3. Upgrade `DirectHTTPSession` into `BrokDirectEngine`:
   - Add `AnthropicMessagesWire.swift` (streaming SSE `/v1/messages`, tool calls, extended thinking + signatures, ephemeral prompt caching).
   - Expand `ProviderTable.swift` with all 40+ BYOK providers from `nod/src/shared/models.ts` (including xAI Grok, OpenAI, Anthropic, Google Gemini, OpenRouter, Groq, DeepSeek, Mistral, Ollama, LM Studio, gateways).
   - Port Nod's effort clamping (`lightestEffort`, `checkEffort`), backup model failover chain (pre-commit only), helper model routing slot, and `InProcessToolDispatcher`.
4. Implement `usage.sqlite` idempotent cost ledger (`UsageLedger`) using embedded `models-dev.json` pricing.
5. **Exit Gate:** Unit + live/fixture stream tests pass for both OpenAI (`/chat/completions` & `/responses`) and Anthropic (`/v1/messages`) wires, tool-calling loops, backup failover, Stop turn-fencing, and cost ledger deduplication.

### Phase 2: OpenCode ACP & Antigravity CLI (`agy acp`) Drivers
1. Adapt `OpenCodeDriver.swift` to inject `BrokCore`'s Keychain BYOK connections via `OPENCODE_CONFIG_CONTENT` and attach `brok-browser-mcp`.
2. Build `AntigravityDriver.swift` on top of `ACPSession.swift`:
   - Discover `agy` binary (`~/.local/bin/agy`, Homebrew, `/Applications/Antigravity.app`).
   - Spawn `agy acp --stdio --sandbox --disable-telemetry` with granted workspace directories and `brok-browser-mcp`.
   - Retain & wire `~/.gemini/antigravity/conversation_summaries.db` live session watcher into the Tasks & Projects shelf.
3. Expose per-agent / per-turn engine selector in UI: **Brok Native (BYOK)** (default), **OpenCode (ACP)**, or **Antigravity (`agy` ACP)**.
4. **Exit Gate:** Contract tests verify ACP handshake, streaming deltas, tool approval gating, and clean `StopLadder` cancellation for both `opencode acp` and `agy acp`.

### Phase 3: Nod 5-Area Scoped Memory, Evidence Recall & Learned Skills
1. Build `memory.sqlite` schema + FTS5 virtual indices supporting Serein's 3 scopes (`person`, `team`, `assistant`) across Nod's 5 areas (`about`, `preferences`, `people`, `routines`, `lessons`).
2. Implement `MemoryCurator.swift` (triggered by `memory_learn`, reading verified owner messages only, enforcing source message ID citations & 400-char support quotes) and hourly/idle archival maintenance.
3. Implement `EvidenceSelector.swift` (1,000 ms bounded helper-model query expansion & ranking + instant FTS5 fallback + per-session dedup tracking) and `HistorySearchTool.swift` (`query`, `from`/`to`, `around`, `cursor`).
4. Port Nod's `ProcedureCurator.swift` for **Learned Procedural Skills** alongside bundled trusted skills (`Sources/BrokMac/Resources/Skills/`).
5. Build the **Memory & Skills** native SwiftUI management pane (inspect/edit/confirm/archive notes by scope & area, import/export Markdown, inspect learned skills).
6. **Exit Gate:** Prompt-injection regression tests verify untrusted tool output cannot write memory; recall latency stays <= 1,000 ms with deterministic FTS5 fallback.

### Phase 4: Primary "Brok" Coordinator + Multi-Agent Teams & Swarm Board
1. Configure first-run bootstrap to create **Brok** as the flagship personal assistant alongside Serein's multi-agent creator, Team builder, and **Swarm Board** (`SwarmBoardView.swift`).
2. Integrate Nod's **Background Task Sessions** into Brok's main chat (spawning independent background runs from main chat that report progress, inline approval cards, and final files back without a second coordinator LLM call).
3. Enable inter-agent interaction on the Swarm Board: coordinator-to-worker delegation, peer `@mention` messaging, isolated Git worktrees (`SwarmWorktree`), turn-level Git snapshots (`refs/brok/turns/`), and shared `team` / `person` memory access.
4. **Exit Gate:** Multi-agent integration test running 3 concurrent agents on a Swarm Board sharing `team` memory without race conditions or turn-lock violations.

### Phase 5: Connectors, Smart Trust Gate, Vault & Browser/Computer Providers
1. **Smart Trust & Vault (`BrokCore/TrustAndVault`):**
   - Set `AutonomyDial` default to **Smart Trust**.
   - Port Nod's deterministic action-bound `ApprovalGate` (hash-bound to `toolName + canonicalJSON(args)`, single-use confirmation, uncertain side-effect freeze on error).
   - Wrap all external tool/browser/MCP outputs in `<untrusted_data>` blocks + port Nod's automatic **UTC-to-local timezone annotator** (up to 32 timestamps).
   - Wire `SecretVault` (macOS Keychain) private sign-in injection into `BrokBrowserMCP` / WebKit `PageAX` so passwords/2FA never reach LLM prompts.
2. **Connectors (`BrokCore/Connectors`):**
   - Wire native macOS **Mail, Calendar, Reminders, iMessage, and Finder Local Files** (`NativeConnections`).
   - Wire **MCP OAuth 2.1 + PKCE** (`PluginOAuth` / `ConnectorCatalog`) and **BYO Composio** (`ComposioApps`), enforcing Nod's **150-tool-name prompt cap** with `brok_find_tools` / `brok_call_tool` lazy schema + server guide loading.
3. **Browser & Computer Providers (`Seam 2`):**
   - Wrap native WebKit `PageAX` + `BrokBrowserMCP` in `LocalWebKitBrowserProvider` and stub `RemoteCDPBrowserProvider` (ready for Cloud Browser WebSocket CDP endpoints).
   - Wrap Apple `Virtualization.framework` Linux VM, macOS Guest VM, local Docker, and Host Mac Accessibility in `ComputerProviderPort` alongside `HostedComputer`'s E2B/Daytona/SSH capability descriptors.
4. **Exit Gate:** Security invariant suite verifying zero credential exposure in transcripts, untrusted content isolation, timezone annotation accuracy, and lazy MCP tool loading beyond 150 tools.

### Phase 6: Unified Scheduler, Proactivity Observer & Local Voice
1. Unify Serein's routines/watches (`RoutineRules`, `RelaySchedule`) with cron scheduling, `IOPMAssertion` keep-awake-on-AC-power, sleep-miss recovery cards, and consecutive-failure circuit breakers.
2. Port Nod's **Proactivity Observer** (`ProactivityObserver.swift`): background read-only polling across enabled Mail/Calendar/MCP sources that creates Trust-gated draft tasks when actionable events occur.
3. Wire local Metal `CTranscribe` (`transcribe.cpp`) dictation + global `⌘E` Quick Bar + floating `VoicePillPanel` + native `AVSpeechSynthesizer` spoken responses.
4. **Exit Gate:** Scheduler & proactivity tests covering missed-while-asleep detection, circuit-breaker auto-pause, and background observer draft creation with zero unauthorized external writes.

### Phase 7: `BrokAssets` Integration, Onboarding Polish & Release Packaging
1. Integrate the new **Native SwiftUI + SVG/PNG Asset Pipeline** (`BrokStageView` state animations + custom Brok Bot icons, app icon `.icns`, onboarding hero art, and wallpapers per `docs/ASSET_SPEC.md`).
2. Build BYOK-first **Welcome & Onboarding Flow**:
   - Step 1: Connect a BYOK Model Provider (paste API key for Grok/xAI, Anthropic, OpenAI, Gemini, OpenRouter, or 1-click auto-detect local Ollama / LM Studio; optional toggle to enable installed `agy` or `opencode`).
   - Step 2: Grant optional macOS permissions (Mail/Calendar/Reminders, Accessibility/Screen Recording, Microphone for local dictation).
   - Step 3: Meet **Brok** (with quick starter prompt cards & `⌘E` shortcut tutorial).
3. Finalize `scripts/build.sh` and `scripts/verify_package.py` to produce a signed/notarizable universal `Brok.app` + `.dmg`/`.zip` with zero bundled Node/Electron/WebGL bloat.
4. **Exit Gate:** Cold start < 400 ms, idle RAM < 120 MB, full `verify_package.py` pass, and mock `RemoteCloudRuntime` + `RemoteCDPBrowserProvider` contract tests green.

---

## 6. Verification & Regression Test Strategy

Following the strict testing discipline of both `nod` and `Serein-Bot`, tests focus exclusively on real behavioral contracts and safety invariants (no tautological UI-copy tests, no live model or real account calls in automated CI):

1. **Core Harness & Fencing (`BrokCoreTests`):** Sequential turn locking per session, concurrent multi-agent Swarm Board runs, mid-turn steering, `Stop` fence-token revocation refusing late writes, and Git ref turn undo (`refs/brok/turns/`).
2. **Wire & ACP Protocol Fixtures (`BrokEnginesTests`):** Recorded SSE fixtures for OpenAI Chat Completions, OpenAI Responses, and Anthropic Messages (including thinking blocks, tool calls, HTTP 429 pre-commit retry, and context-limit shortening), plus stdio JSON-RPC mock processes for `opencode acp` and `agy acp`.
3. **Memory & Prompt-Injection Safety:** Verifies `MemoryCurator` refuses notes without matching owner message IDs, untrusted `<untrusted_data>` blocks never satisfy `Smart Trust` owner-intent checks, and Vault secrets are redacted across all error/log paths.
4. **Cloud Seam Contract Tests:** Runs the ViewModel command/event suite against an in-memory mock `RemoteCloudRuntime` and `RemoteCDPBrowserProvider` to ensure the v2 24/7 Cloud boundary never regresses as macOS UI evolves.
