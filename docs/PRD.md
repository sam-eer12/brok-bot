# Brok Bot — Product Requirements Document (PRD)

**Product Name:** Brok Bot  
**License:** Apache-2.0 (preserving MIT / Apache-2.0 third-party notices)  
**Target Platform (v1.0):** Native macOS 14.0+ (Sonoma or later, Apple Silicon & Intel Universal)  
**Future Platform (v2.0 Seam):** 24/7 Cloud Agent & Cloud Browser Runtime  
**Cost Model:** 100% Free & Open Source ($0 platform fee; Bring-Your-Own-Key + Local Models + Local On-Device Voice)

---

## 1. Executive Summary & Vision

**Brok Bot** is an open-source, native macOS personal AI agent and multi-agent workspace built as a free, self-sovereign alternative to Grok Bot and heavy Electron desktop agents.

Brok Bot combines the best of two worlds into a **single pure-Swift native macOS application**:
1. **Cognitive & Safety Framework inspired by Nod (`n8n-io/nod`):** Structured 5-area owner memory with evidence retrieval, learned procedural skills, 40+ provider BYOK model routing with automatic failover and exact USD cost ledger, background proactivity & cron scheduling, and an action-bound Trust & Vault security gate that keeps passwords, 2FA codes, and payment cards out of LLM prompts.
2. **Native macOS UX, Multi-Agent Swarm & Execution Shell derived from Serein (`Serein-Bot`):** Fast, zero-Electron AppKit + SwiftUI interface (`⌘E` quick launcher, Today view, concurrent task shelf), full multi-agent & team creation with an interactive **Swarm Board** where agents collaborate with each other, built-in native WebKit agent browser (`BrowserMCP`), native macOS Virtualization/Sandbox computer use, on-device Metal voice dictation (`transcribe.cpp`), and background **OpenCode ACP** + **Antigravity CLI (`agy acp`)** coding harnesses.

At the architectural boundary, Brok Bot ships with a **dual-seam cloud extension layer** so that while v1 runs 100% locally on the user's Mac, future versions can seamlessly attach to a **24/7 Cloud Agent daemon** and **Cloud Sandbox / Browser providers** (E2B, Daytona, remote CDP / Browserbase).

---

## 2. Problem Statement & Positioning

| Existing Approach | Strengths | Critical Gaps Brok Bot Solves |
| :--- | :--- | :--- |
| **Proprietary Desktop Agents (Grok Bot, etc.)** | Polished UI, persistent assistants, computer & browser use | Closed-source, vendor lock-in, opaque data storage, mandatory recurring subscription fees. |
| **Nod Desktop (`nod`)** | Exceptional memory architecture, BYOK breadth, proactivity engine, Trust/Vault safety invariants, scheduling | Ships as a heavy Electron + React wrapper bundling Node.js, PostgreSQL 17, and a multi-GB Lima Ubuntu Docker VM; single-agent only (no multi-agent teams or swarm board). |
| **Serein (`Serein-Bot`)** | Pure Swift native macOS UI, multi-agent teams & Swarm Board, native WebKit `BrowserMCP`, Apple `Virtualization.framework`, Metal dictation | Built primarily around wrapping 7 external subscription CLIs rather than a first-class multi-provider native BYOK runtime; lacks Nod's structured 5-area curated memory tree, learned skills, and evidence-ranked recall; uses heavy WebGL Three.js WKWebView hologram & MP4 assets. |

**Brok Bot's Wedge:** Pure native macOS performance (~10x lower idle memory than Electron), BYOK-first pure Swift agent runtime (plus OpenCode ACP & Antigravity CLI ACP for deep coding), one flagship primary assistant (**Brok**) alongside user-created multi-agent teams & Swarm Boards, and zero platform fees or telemetry.

---

## 3. Target Personas

1. **The Power Builder & Indie Hacker:** Runs multiple BYOK keys (Anthropic, OpenAI, xAI Grok, OpenRouter, Groq) plus local Ollama/LM Studio models and Antigravity CLI / OpenCode; wants a main personal assistant ("Brok") plus specialized agent teams (Researcher, Ops, Coder, QA) collaborating on a Swarm Board.
2. **The Privacy-First Knowledge Worker:** Wants an assistant that triages macOS Mail, Calendar, Reminders, iMessage, and authenticated web apps locally on their Mac—with passwords stayed locked in macOS Keychain/Vault and zero data sent to an intermediary SaaS proxy.
3. **The Always-On Automator (v1 Local -> v2 Cloud):** Schedules recurring morning briefings, page/inbox watches, and multi-step browser workflows locally today, and wants a clean upgrade path to offload 24/7 routines and cloud browsers later.

---

## 4. Core Product Requirements

### 4.1 Agent Topology: Primary "Brok" Assistant + Full Multi-Agent Swarm
- **Primary Default Assistant ("Brok"):** Every new installation starts with **Brok** as the main coordinator assistant, pre-wired to owner-level memory, connected apps, schedules, and proactivity watches.
- **Background Task Sessions (Nod Pattern):** Within Brok's main conversation, short requests are answered inline while complex or long-running jobs spawn isolated background task sessions that report progress, approval cards, and final artifacts back to the main thread without blocking chat.
- **Custom Agents, Teams & Swarm Board (Full Serein Mode):**
  - Users can create unlimited custom agents (each with its own persona, system instructions, preferred BYOK model & thinking effort, tool/connector scope, autonomy level, and computer sandbox target) and group them into **Teams**.
  - **Inter-Agent Interaction:** Agents can delegate subtasks, hand off context, review each other's output, and post structured updates on the **Swarm Board** (`@mention` / coordinator-worker / peer-review patterns).
  - **Concurrency:** Up to **3 concurrent active agent processes/turns** by default (configurable in Settings based on system RAM/provider rate limits), each isolated in its own turn lock and permission scope, plus Git ref turn snapshots (`refs/brok/turns/`) for one-click **Undo Turn**.

### 4.2 Pure-Swift BYOK Model Integration & Cost Ledger
- **Native Swift Multi-Wire BYOK Engine (Primary):**
  - First-class native Swift streaming + tool-calling client supporting:
    - **OpenAI Chat Completions & Responses API** (`openai`, `xai` / Grok, `google` Gemini OpenAI-compat, `openrouter`, `groq`, `deepseek`, `mistral`, `together`, `cerebras`, `fireworks`, `perplexity`, `qwen`, `moonshot`, `minimax`, `ollama`, `lm-studio`, custom OpenAI-compatible endpoints).
    - **Native Anthropic Messages API (`/v1/messages`)** in Swift (streaming SSE, tool use, prompt caching headers, and extended thinking blocks—removing any requirement to install Claude Code CLI for Anthropic keys).
    - **Cloud Enterprise Endpoints** (Azure OpenAI, AWS Bedrock / Cloudflare AI Gateway / Vercel AI Gateway compatible endpoints).
- **Model Resilience & Controls (Ported from Nod):**
  - **Reasoning / Thinking Effort Picker:** Per-turn and per-agent effort selection (`off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`) automatically clamped to what the selected model supports.
  - **Backup / Fallback Models:** Ordered fallback chain for read-only/pre-commit model failures and helper tasks (memory curation, search query expansion, title generation).
  - **Dedicated Helper Model Slot:** Ability to assign a fast, low-cost or local model for background memory curation, classification, and evidence ranking.
  - **Single Source-of-Truth Cost Ledger (`usage.sqlite`):** Every primary, subagent, swarm, memory-curator, and compaction call records an idempotent usage row (input, output, cached tokens, estimated USD cost from embedded `models-dev` catalog + custom pricing overrides).
  - **Zero Key Leakage:** API keys live exclusively in **macOS Keychain**; keys never enter prompts, logs, browser contexts, or sandboxed child shells.

### 4.3 Optional Power-User Coding Harnesses (ACP Drivers Only)
- All legacy third-party CLI wrappers from Serein (Claude Code, Codex, Cursor, Gemini CLI, Grok CLI, Pi/OhMyPi) are **removed** to keep the engine lean.
- Brok Bot retains **only two optional ACP coding drivers** over `ACPSession` JSON-RPC stdio:
  1. **OpenCode ACP (`opencode acp`):** Runs headless in the background; automatically receives the user's Keychain BYOK provider configuration in memory via `OPENCODE_CONFIG_CONTENT`, confined by macOS `sandbox-exec` file guards, and wired to `brok-browser-mcp`.
  2. **Antigravity CLI ACP (`agy acp --stdio --sandbox`):** Upgrades Serein's read-only Antigravity session viewer into a **full active execution driver** alongside reading `~/.gemini/antigravity/conversation_summaries.db` and linking active workspace sessions.

### 4.4 Context Management, 5-Area Structured Memory & Learned Skills
- **Unified Scoped Memory Store (`memory.sqlite`):** Combines Nod's structured 5-area taxonomy with Serein's multi-agent scoping (`person` shared across all agents, `team:<id>` shared within a team, `assistant:<id>` private to one agent):
  - `about` — Who the owner is
  - `preferences` — How the owner wants work and communication done
  - `people` — Contacts, roles, and relationships
  - `routines` — Recurring workflows the owner described
  - `lessons` — Explicit corrections and pitfalls to avoid
- **Curated Memory Integrity (Nod Safety Invariant):**
  - The acting agent **never writes raw memory notes directly** (preventing prompt-injection persistence from untrusted web pages or emails).
  - When the agent calls `memory_learn` citing owner message IDs, a separate **Memory Curator** pass extracts notes strictly from verified owner messages, attaches support quotes and provenance (`person`, `imported`, `mail` style-only), and marks entries `confirmed` or `tentative`.
  - Hourly/idle maintenance archives superseded entries instead of destructively deleting history.
- **Pre-Turn Evidence Retrieval & History Search:**
  - Full L0 memory index injected cleanly into context (`area/slug: text`), with `memory_read` and `memory_find` tools.
  - Pre-turn retrieval (bounded 1-second deadline with instant lexical FTS5 fallback) ranks relevant memory notes + older conversation excerpts (`history_search` with date range and `around` message windowing).
  - Resumed sessions track already-delivered evidence IDs to avoid repeating unchanged context packets.
- **Learned Procedural Skills & Trusted Skill Library:**
  - Ships bundled trusted task guides (`Skills/` Markdown + YAML frontmatter) plus **Learned Skills**—reusable, PII-free step-by-step procedures curated after successful complex runs, plus user-installed plugin skills.

### 4.5 Connectors, Native macOS Apps & Lazy Tool Context
- **v1 Connector Suite (100% Local & Serverless OAuth):**
  1. **Native macOS Integrations (`NativeConnections`):** Direct local bridges to macOS **Mail, Calendar, Reminders, and Messages (iMessage)** plus Finder **Local Files** (explicitly granted folders only).
  2. **One-Click Remote & Local MCP Servers:** OAuth 2.1 Dynamic Client Registration + PKCE (`PluginOAuth`), personal access token validation (`KeySignIn`), and custom HTTP/SSE or stdio MCP servers.
  3. **BYO Composio Integrations:** Optional user-supplied Composio API key stored in Keychain unlocking 100+ OAuth SaaS toolkits directly from Swift without any Brok-hosted proxy server.
- **Context-Efficient Tool Loading & Timezone Annotation (Ported from Nod):**
  - Caps upfront MCP tool name listings in prompt context to **150 tool names** across connected servers; overflow tools are discovered and invoked on demand via `brok_find_tools` and `brok_call_tool` (returning the server's usage guide on first load).
  - Structured connector outputs automatically annotate up to 32 UTC/offset timestamps with the owner's local timezone inside `<untrusted_data>` blocks without mutating raw source fields.
- **Deferred from v1 (v2 Cloud Seam):** Phone bot messaging channels (Telegram, WhatsApp, Slack, Discord) are excluded from the v1 Mac app and reserved for the v2 24/7 Cloud runtime via `ChannelTransportPort`.

### 4.6 Native Browser Use & Computer Use
- **Browser Use (`BrokBrowserMCP` + Native WebKit `PageAX`):**
  - Built-in multi-tab agent browser powered by WebKit with accessibility-tree snapshots, element targeting (`PagePoint.js`, `PageKit.js`), tab isolation per task/subagent, visual **Takeover Cards** (for CAPTCHAs, 2FA, or human login handoff), and optional Safari/Chromium bookmark & cookie import.
  - Agents never run brittle ad-hoc scraping regexes on host state; saved Vault logins fill via the private host sign-in flow so passwords never enter model context.
- **Computer Use (`ComputerProviderPort`):**
  - Supports 4 local macOS execution environments:
    1. **Built-in Isolated Linux VM** (Apple `Virtualization.framework`, zero direct NIC—egress mediated strictly through Brok's host proxy & site allowlist/denylist, pause-to-disk, instant snapshot reset).
    2. **Virtual macOS Guest** (`MacGuest` / `MacProvision` via `Virtualization.framework`).
    3. **Docker on Mac** (for users who prefer local Docker containers).
    4. **Direct macOS Host Desktop / Accessibility** (opt-in per task with macOS Accessibility & Screen Recording permissions, guarded by `sandbox-exec` path grants and Trust approvals).

### 4.7 Scheduling, Routines & Proactivity Engine
- **Unified Scheduler (`BrokScheduler`):**
  - Supports cron expressions, natural-language recurring routines (*"Every weekday at 9:00 AM"*), one-shot timers/reminders, and **Watches** (URL change watches & connector/inbox state watches).
  - Power management: Optionally holds a macOS `IOPMAssertion` (*Keep awake while plugged in and schedules/tasks are active*) and detects missed runs across Mac sleep, surfacing a *"Missed while asleep — Run now?"* card on wake.
  - Failure circuit breaker: Automatically pauses routines after consecutive failures or weekly token budget limits and flags them under **Needs You**.
- **Proactivity Observer (Ported from Nod):**
  - One background observer periodically polls enabled read-only app sources (Mail, Calendar, connected MCP apps), triages new items without side effects, and spawns separate Trust-gated task drafts (e.g., pre-drafted email replies or conflict alerts) when actionable.

### 4.8 Safety, Trust Gate & Configurable Autonomy Dial
- **Autonomy Dial (3 Modes, Configurable Globally & Per-Agent):**
  1. **Smart Trust — Default (Recommended):** Safe reads, web research, memory search, and isolated VM/sandbox commands execute seamlessly. Any action that **commits externally or touches sensitive state** (sending email/iMessage, calendar writes, host Mac app control, account sign-in, Vault credential use, or modifying Brok settings) passes through **Nod's deterministic Trust Gate**.
  2. **Allow All:** Autonomous execution across tools, **except** payments to unnamed sites and destructive host actions outside granted folders.
  3. **Ask Every Step:** Requires explicit approval before every non-read tool or browser action.
- **Non-Negotiable Safety Invariants:**
  - Confirmations bind cryptographically/structurally to the **exact tool name and canonical arguments**.
  - **Uncertain side-effects never auto-retry:** Once a tool with external side effects starts, transport failures mark it uncertain rather than re-running it.
  - **Turn Lease & Fence Token (`withTurnLock`):** Clicking **Stop** immediately revokes the turn's monotonic fence token, cancelling in-flight HTTP/socket holds and refusing late database or tool writes.
  - **Untrusted Content Fencing:** All web pages, emails, MCP payloads, and file contents enter model context wrapped as untrusted data and can never satisfy an owner-intent Trust check.
  - **Sandboxed Artifact Viewer:** Generated HTML/visual artifacts render strictly inside an isolated `WKWebView` / sandboxed `srcdoc` with a no-network CSP.

### 4.9 Local On-Device Voice ($0 Speech)
- **Speech-to-Text (STT):** Local Metal GPU-accelerated dictation via `transcribe.cpp` (`CTranscribe.xcframework`), accessible from the global `⌘E` launcher, chat composer mic, and floating **Voice Pill** (`VoicePillPanel`).
- **Text-to-Speech (TTS):** Local macOS native speech synthesis (`AVSpeechSynthesizer`) for optional spoken replies and voice-pill call mode—zero cloud speech API keys or per-minute costs.

### 4.10 Native macOS UI & New `BrokAssets` Visual System
- **UI Surfaces (Adapted from Serein):**
  - **Main Window:** Flat high-contrast Grok-inspired dark (`#121212` / `#0E0E0E`) and light palettes (`ThemeTokens`), `Geist` & `GeistMono` typography, collapsible sidebar (Today, Brok Main Thread, Custom Agents & Teams, Swarm Board, Automations/Schedules, Connected Apps & Vault, Memory & Skills, Usage Dashboard, Settings).
  - **Global Quick Bar (`⌘E`) & Floating Voice Pill:** Summon Brok or any custom agent over any macOS app with active window/tab context.
  - **Rich Turn Cards:** Live Thinking Trail, collapsible Tool Call & Diff cards, inline Approval & Browser Takeover cards, clickable `ask_user` choice chips, and split-pane Artifact/Browser preview.
- **Asset Pipeline Overhaul (`BrokAssets`):**
  - **Removed:** Serein's WebGL Three.js WKWebView hologram (`Avatar/avatar.bundle.js`, `RelayAvatarEngine`) and MP4 video loops (`setup-logo.mp4`, `sidebar-header.mp4`).
  - **Added:** Pure **Native SwiftUI + SVG/PNG Asset Pipeline** anchored on the **Brok Bot logo**:
    - Native SwiftUI vector/sprite state animations (`BrokStageView`) for agent states (`idle`, `listening`, `thinking`, `working`, `speaking`, `needsApproval`, `error`) using hardware-accelerated SwiftUI `Canvas` / phase animators with near-zero idle CPU/GPU cost.
    - Custom generated high-res PNG/WebP wallpapers, onboarding hero illustrations, agent team avatars, and crisp SF Symbols + custom SVG connector/brand icons.

---

## 5. Future 24/7 Cloud Agent & Cloud Browser Requirements (Open Seams)

While v1 executes locally on macOS, **every core boundary in v1 MUST respect two architectural seams** so v2 Cloud support requires zero UI or engine rewrite:

1. **Seam 1 — `RuntimeBackendPort` (Local In-Process vs. Remote 24/7 Cloud Daemon):**
   - The SwiftUI/AppKit presentation layer communicates with the orchestrator exclusively through an async Swift protocol (`RuntimeBackendPort`) emitting typed `ThreadEvent` streams and accepting `TurnSubmission`, `ApprovalDecision`, and `ScheduleMutation` commands.
   - In v1, `LocalSwiftRuntime` implements this in-process.
   - In v2, `RemoteCloudRuntime` implements the exact same protocol over authenticated HTTPS + WSS/SSE against a 24/7 cloud daemon (enabling lid-closed cron execution, always-on proactivity watches, and future Telegram/WhatsApp/Slack webhooks) with profile switching or thread handoff.
2. **Seam 2 — `ComputerProviderPort` & `BrowserProviderPort` (Local vs. Cloud Compute/Browsers):**
   - Computer execution and browser automation sit behind provider protocols already partially modeled in `HostedComputer.swift`.
   - Local providers: `BuiltInLinuxVMProvider`, `MacOSGuestVMProvider`, `LocalDockerProvider`, `HostMacDesktopProvider`, and `LocalWebKitBrowserProvider`.
   - Cloud providers (stubbed/extensible in v1, expanded in v2): `E2BSandboxProvider`, `DaytonaSandboxProvider`, `SSHRemoteMachineProvider`, and `RemoteCDPBrowserProvider` (compatible with Browserbase, Steel, or self-hosted containerized Chromium over WebSocket CDP/MCP).

---

## 6. Explicit Non-Goals (v1.0)

- **No Electron, React, Node.js server, or local PostgreSQL daemon** bundled in the macOS app.
- **No paid/cloud TTS or STT APIs** (ElevenLabs/OpenAI Whisper cloud endpoints omitted in favor of 100% free local `transcribe.cpp` + macOS `AVSpeechSynthesizer`).
- **No phone messaging bot adapters** (Telegram, WhatsApp, Discord, Slack) in v1.0—deferred to the 24/7 Cloud daemon phase.
- **No legacy third-party subscription CLI wrappers** beyond **OpenCode ACP** and **Antigravity CLI ACP** (`ClaudeDriver`, `CodexDriver`, `CursorDriver`, `GeminiDriver`, `GrokDriver`, `PiDriver` are removed).
- **No telemetry, analytics, or vendor proxy servers** (PostHog, n8n feedback/proxy endpoints, and Serein release phone-home checks are completely stripped; Sparkle auto-update points solely to Brok Bot's own GitHub Releases).

---

## 7. Success Metrics for v1.0

1. **Native Footprint:** Cold launch to interactive `⌘E` / main chat in **< 400 ms**; idle RAM footprint **< 120 MB** (eliminating both Electron and Serein's background Three.js WebView).
2. **Zero-CLI Onboarding:** A user can paste a single BYOK API key (e.g., Anthropic, OpenAI, xAI Grok, OpenRouter) or select local Ollama/LM Studio and immediately run multi-tool browser, file, memory, and multi-agent swarm tasks without installing any CLI tools.
3. **Safety & Determinism:** 100% of external commits in *Smart Trust* mode pass through the deterministic Trust Gate; zero secrets/passwords ever appear in LLM request payloads, transcripts, or diagnostic logs.
4. **Cloud Readiness:** Adding a mock `RemoteCloudRuntime` or `RemoteCDPBrowserProvider` passes contract tests without modifying a single SwiftUI view file.
