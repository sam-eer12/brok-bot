<p align="center">
  <img src="assets/brok-bot-icon.svg" alt="Brok Bot" width="96" height="96" />
</p>

<h1 align="center">Brok Bot</h1>

<p align="center">
  <a href="https://github.com/sam-eer12/brok-bot/actions/workflows/ci.yml"><img src="https://github.com/sam-eer12/brok-bot/actions/workflows/ci.yml/badge.svg" alt="Build for macOS" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple&logoColor=white" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6.0" />
  <a href="VERSION"><img src="https://img.shields.io/badge/version-1.1.0-blue" alt="Version 1.1.0" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/sam-eer12/brok-bot?color=2ea44f" alt="License" /></a>
  <a href="https://github.com/sam-eer12/brok-bot/commits/main"><img src="https://img.shields.io/github/last-commit/sam-eer12/brok-bot?logo=github" alt="Last Commit" /></a>
  <a href="https://github.com/sam-eer12/brok-bot/stargazers"><img src="https://img.shields.io/github/stars/sam-eer12/brok-bot?style=flat&logo=github" alt="GitHub Stars" /></a>
</p>

**An open-source, native macOS personal AI agent and multi-agent workspace.**

Brok Bot is a pure-Swift macOS 14+ application (Apple Silicon) with zero Electron overhead, zero platform fees, and zero telemetry. It combines structured owner memory, multi-provider Bring-Your-Own-Key (BYOK) model routing, and an action-bound Trust & Vault security gate with a fast AppKit/SwiftUI interface, multi-agent Swarm Boards, native WebKit browser automation, and sandboxed computer use.

---

## Key Features

- **Primary Assistant + Multi-Agent Swarm:** Start with **Brok**, your primary coordinator assistant, or build custom agents and teams that collaborate on an interactive **Swarm Board** (`@mention`, coordinator-worker, and peer-review workflows) with per-turn Git ref snapshots (`refs/brok/turns/`) for one-click **Undo Turn**.
- **Pure-Swift BYOK & Local Models:** Native Swift streaming and tool-calling clients for **OpenAI Chat Completions & Responses**, **Anthropic Messages** (`/v1/messages` with extended thinking and prompt caching), **40+ OpenAI-compatible providers** (xAI Grok, Gemini, OpenRouter, Groq, DeepSeek, Mistral, Together, Ollama, LM Studio, etc.), and a built-in local `llama.cpp` server. Includes per-turn thinking-effort controls, fallback chains, and an idempotent SQLite USD cost ledger (`usage.sqlite`).
- **Optional ACP Coding Harnesses:** Supports **OpenCode ACP** (`opencode acp`) and **Antigravity CLI ACP** (`agy acp`) over JSON-RPC stdio, confined by macOS `sandbox-exec` and wired with Keychain credentials in memory.
- **5-Area Curated Memory & Learned Skills:** Scoped SQLite memory (`memory.sqlite`) across `about`, `preferences`, `people`, `routines`, and `lessons` (`person`, `team:<id>`, `assistant:<id>`). A dedicated **Memory Curator** ensures untrusted web/email content never persists directly into memory, paired with fast pre-turn evidence retrieval and reusable **Learned Skills**.
- **Trust & Vault Security Gate:** API keys and saved site credentials stay in **macOS Keychain** and never enter LLM prompts, logs, or child shells. Configurable **Autonomy Dial** per agent and globally, with action-bound approval cards for side effects.
- **Native Browser & Computer Use:** Built-in multi-tab WebKit agent browser (`brok-browser-mcp`) with accessibility-tree targeting and visual **Takeover Cards** for logins/2FA/CAPTCHAs, plus 4 local computer-use environments: isolated Linux VM (`Virtualization.framework`), Virtual macOS Guest, Docker, and opt-in macOS Host Desktop.
- **Native macOS Connectors & MCP:** Direct local bridges to Mail, Calendar, Reminders, Messages, and granted Finder folders; OAuth 2.1 + PKCE remote/local MCP servers with lazy tool loading (150-tool prompt cap via `brok_find_tools` / `brok_call_tool`); and optional BYO Composio integrations.
- **Scheduling, Proactivity & On-Device Voice:** Cron and natural-language routines, URL/inbox watches, sleep/wake missed-run recovery, background proactivity triage, and local Metal voice dictation via `transcribe.cpp`.

---

## Architecture

Brok Bot is structured as a modular Swift 6.0 package (`Package.swift`) with strict separation between core domain logic, provider wires, and the macOS UI shell:

| Target | Purpose |
| :--- | :--- |
| `BrokCore` | Domain layer: memory curator, turn fencing, work ledger, usage ledger, trust gate, theme, provider templates, PKCE, and cloud seams (no AppKit/SwiftUI/WebKit imports). |
| `BrokEngines` | Native BYOK wires (OpenAI Chat/Responses, Anthropic Messages) and ACP drivers (`opencode`, `agy`). |
| `BrokProviders` | Local Seam 2 providers: WebKit browser, VMs, host computer, native Mac connectors, and voice. |
| `BrokKitSupport` | Zero-dependency utilities (HTTP, TLS, HTML, file I/O, keys, passwords, UI helpers). |
| `BrokKit` | App shell core organized by domain, re-exporting `BrokKitSupport`. |
| `BrokKitFormal` | Bounded exhaustive model checkers over `BrokKit` state machines (`--verify-formal`). |
| `BrokHarness` | Agent turn runner (`Engines` actor, ACP sessions, direct BYOK sessions). |
| `BrokMac` | Native macOS 14+ AppKit + SwiftUI app (`Brok Bot`) with `CTranscribe` and `Sparkle`. |
| `BrokBrowserMCP` | `brok-browser-mcp` executable for WebKit browser automation. |
| `BrokProcessHost` | `brok-process-host` isolated subprocess host. |
| `BrokAgent` | `brok-agent` helper executable. |
| `BrokMacGuest` / `BrokMacProvision` | `brok-mac-guest` and `brok-mac-provisioner` for macOS VM guests. |

---

## Requirements

- **macOS 14.0+** (Sonoma or later, Apple Silicon or Intel)
- **Xcode 26.6+** / **Swift 6.0+**

---

## Building & Testing

```bash
# Build all targets and test targets
swift build --build-tests

# Run the Swift Testing suite
swift test --parallel

# Run repository boundary, asset, and privacy guards
python3 scripts/verify_package.py

# Build the release .app bundle into ./dist/Brok.app
./scripts/build.sh
```

---

## Installing to `/Applications`

### Homebrew (Apple Silicon, macOS 14+)

Run these commands with a current Homebrew installation, or follow the [website setup guide](https://brokbot.vercel.app/setup#homebrew).

```bash
brew tap sam-eer12/brok-bot https://github.com/sam-eer12/brok-bot
brew install --cask sam-eer12/brok-bot/brok-bot
```

Homebrew verifies the release archive's SHA-256, installs `Brok.app` in `/Applications`, and removes the app's Gatekeeper quarantine attribute after installation.

To install the latest published version after a release:

```bash
brew update
brew upgrade --cask sam-eer12/brok-bot/brok-bot
```

The [Homebrew CD workflow](.github/workflows/homebrew.yml) synchronizes the cask with the latest stable GitHub release automatically. Maintainers can also run it manually from the Actions tab to resync the cask.

### Manual installation

If you built `Brok.app` locally or downloaded a release archive, copy it to `/Applications` and remove the macOS Gatekeeper quarantine attribute so it launches directly without needing to approve it in **System Settings › Privacy & Security**:

```bash
# Copy a local build into /Applications (or drag the unzipped Brok.app there)
cp -R dist/Brok.app /Applications/Brok.app

# Clear the quarantine attribute so macOS opens the app directly
xattr -dr com.apple.quarantine "/Applications/Brok.app"
```

---

## Documentation

- [Product Requirements Document](docs/PRD.md)
- [Implementation Plan](docs/IMPLEMENTATION_PLAN.md)
- [Security, Performance & macOS Messages Work Plan](docs/SECURITY_PERFORMANCE_MESSAGES_PLAN.md) · [Checkpoint Log](docs/SECURITY_PERFORMANCE_MESSAGES_PLAN.md#checkpoint-log)
- [Asset Specification](docs/ASSET_SPEC.md)
- [Third-Party Notices](docs/THIRD_PARTY_NOTICES.md)

---

## Commit History & Activity

<p align="center">
  <a href="https://github.com/sam-eer12/brok-bot/graphs/commit-activity"><img src="https://img.shields.io/github/commit-activity/m/sam-eer12/brok-bot?style=flat&logo=git" alt="Monthly Commit Activity" /></a>
  <a href="https://github.com/sam-eer12/brok-bot/graphs/contributors"><img src="https://img.shields.io/github/contributors/sam-eer12/brok-bot?style=flat&logo=github" alt="Contributors" /></a>
</p>

```mermaid
xychart-beta
    title "Commit History (main)"
    x-axis ["Dec 09", "Dec 10"]
    y-axis "Commits" 0 --> 25
    bar [20, 13]
    line [20, 13]
```

### Star History

<a href="https://star-history.com/#sam-eer12/brok-bot&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=sam-eer12/brok-bot&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=sam-eer12/brok-bot&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=sam-eer12/brok-bot&type=Date" />
  </picture>
</a>

### Contributors

<a href="https://github.com/sam-eer12/brok-bot/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=sam-eer12/brok-bot" alt="Contributors" />
</a>

---

## License & Attribution

Licensed under the **Apache License, Version 2.0**. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for full license text and attributions to [Nod](https://github.com/n8n-io/nod) (Apache-2.0) and [Serein](https://github.com/Serein-Bot) (MIT).
