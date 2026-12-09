# Brok Bot — Visual Identity & Asset Replacement Specification (`BrokAssets`)

This document inventories every visual asset inherited from `Serein-Bot` that will be **removed or replaced**, and defines the exact **Native SwiftUI + SVG/PNG Asset Pipeline** we will generate once the user supplies the base **Brok Bot logo**.

---

## 1. Why We Are Replacing Serein's Asset Pipeline

`Serein-Bot` currently bundles heavy web/video assets inside its macOS app target:
- **`Sources/Serein/Avatar/avatar.bundle.js` (527 KB Three.js bundle) + `RelayAvatarEngine`:** Spawns a persistent background `WKWebView` running a 60 FPS WebGL hologram shader for the chat header, settings preview, and floating `⌥Space` overlay.
- **`Sources/Serein/Wallpapers/setup-logo.mp4` (345 KB) & `sidebar-header.mp4` (138 KB):** Embedded H.264 video loops requiring `AVPlayer` instances in UI chrome.
- **`Sources/Serein/Wallpapers/SereinAscii.jpg` & `LakeVillage.jpg` (~1.8 MB):** Serein-branded raster backdrops.
- **Serein Brand Marks:** `assets/serein-icon.svg`, `serein-icon-small.svg`, `Icons/serein-app-icon.svg`, `serein-app-icon-light.svg`, `serein-mark.svg`, `serein-mark-working.svg`, `.github/assets/serein-mark-*.svg`.
- **Removed CLI Marks:** Icons for removed drivers (`harness-claudecode.svg`, `harness-codex.svg`, `harness-cursor.svg`, `harness-ohmypi.svg`, `harness-pi.svg`) are pruned, keeping only `logo-antigravity.svg`, `harness-opencode.svg`, and BYOK model provider marks (`harness-grok.svg`, `openai-mark.svg`, `claude-mark.svg`, etc.).

Replacing these with **Native SwiftUI (`Canvas` / `PhaseAnimator` / `TimelineView`) + Crisp SVG & High-DPI PNGs** eliminates background WebKit GPU processes, cuts idle RAM significantly, and gives Brok Bot its own unmistakable identity.

---

## 2. Asset Inventory & Target Replacement Manifest

All brand and visual assets will live under `Sources/BrokMac/Resources/BrokAssets/` (plus repository-level marks in `assets/` and `.github/assets/`).

### 2.1 User-Provided Anchor Assets (Inputs)
Drop your existing logo files into `assets/brand-source/` when ready for asset generation:
- Primary **Brok Bot Logo Mark** (SVG or high-res transparent PNG)
- Optional wordmark or brand accent hex palette overrides (defaults to Grok-inspired flat `#121212` obsidian dark / `#F5F5F5` crisp ink + Brok primary accent)

### 2.2 App Icons & Menu Bar Marks (To Generate from Logo)

| Asset Path | Format & Dimensions | Usage |
| :--- | :--- | :--- |
| `Sources/BrokMac/Resources/BrokAssets/AppIcon/AppIcon.appiconset/` | macOS `.icns` / PNG set (`16`, `32`, `64`, `128`, `256`, `512`, `1024` px @1x/@2x, Dark & Light macOS squircle variants) | macOS Dock, Finder, Spotlight, `⌘Tab` switcher, DMG installer icon |
| `Sources/BrokMac/Resources/BrokAssets/Icons/brok-mark.svg` | Vector SVG (`24x24` viewBox, monochrome `currentColor` + tinted variant) | Main chat header, primary **Brok** agent badge, empty-state emblem |
| `Sources/BrokMac/Resources/BrokAssets/Icons/brok-menubar-idle.pdf` (or `.svg`) | macOS Template Image (`18x18` pt @1x/@2x, monochrome alpha mask) | macOS status bar menu icon (idle state) |
| `Sources/BrokMac/Resources/BrokAssets/Icons/brok-menubar-working.pdf` (or `.svg`) | macOS Template Image (`18x18` pt @1x/@2x) | macOS status bar menu icon (active turn / background task indicator) |
| `.github/assets/brok-mark-dark.svg` & `brok-mark-light.svg` | Vector SVG (`96x96` viewBox) | GitHub `README.md` adaptive dark/light header |

### 2.3 Native SwiftUI Agent Stage (`BrokStageView.swift` — Replaces `RelayAvatarEngine` & `.mp4`s)

Instead of a Three.js `WKWebView` or `.mp4` video loop, `BrokStageView` renders the **Brok** mark + layered SVG/PNG plates animated with native SwiftUI spring/phase shaders across **7 deterministic states**:

| State Enum (`BrokVisualState`) | Visual Behavior (`BrokStageView`) | Accompanying Generated Asset Layer |
| :--- | :--- | :--- |
| `.idle` | Subtle breathing ambient glow (0 FPS when unfocused/occluded; low-power SwiftUI opacity pulse when active) | `AgentStates/brok-state-idle@2x.png` + `brok-mark.svg` |
| `.listening` | Reactive audio-level waveform ring driven directly by `CTranscribe` mic RMS level | Native SwiftUI `Canvas` ring + `brok-mark.svg` |
| `.thinking` | Orbital reasoning pulse / geometric scan ring matching the selected agent's `AssistantTint` | `AgentStates/brok-state-thinking.svg` + SwiftUI rotation/dash phase |
| `.working(activeJobs: Int)` | Multi-node orbital satellites representing active background tasks or concurrent Swarm agents (1–3 nodes) | Native SwiftUI `Canvas` node satellites + `AgentStates/brok-state-working.svg` |
| `.speaking` | Smooth harmonic voice cadence pulse synced to `AVSpeechSynthesizer` utterance delegate | Native SwiftUI `Canvas` + `brok-mark.svg` |
| `.needsYou` | Warm amber attention halo (`ThemeTokens.warning`) indicating a pending Smart Trust Approval or Browser Takeover card | `AgentStates/brok-state-approval.svg` |
| `.error` | Crisp static diagnostic badge (`ThemeTokens.danger`), zero distracting motion | `AgentStates/brok-state-error.svg` |

*Accessibility & Performance Rule:* Respects `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` (switches automatically to crisp static state plates when Reduce Motion is enabled) and consumes **0% CPU/GPU** when the window is occluded or minimized.

### 2.4 Custom Agent & Team Avatars (Multi-Agent & Swarm Board)

Because Brok Bot supports user-created agents, Teams, and the Swarm Board, we replace Serein's generic petals with a curated pack of **12 distinct Archetype Badges** tinted dynamically by `ThemeTokens.assistantTints` (`sky`, `teal`, `violet`, `emerald`, `coral`, `gold`, `rose`, `slate`):

- `Avatars/archetype-brok-prime.svg` (Reserved for the main **Brok** coordinator)
- `Avatars/archetype-researcher.svg`
- `Avatars/archetype-coder.svg`
- `Avatars/archetype-browser-pilot.svg`
- `Avatars/archetype-analyst.svg`
- `Avatars/archetype-writer.svg`
- `Avatars/archetype-ops-guardian.svg`
- `Avatars/archetype-planner.svg`
- `Avatars/archetype-designer.svg`
- `Avatars/archetype-reviewer.svg`
- `Avatars/archetype-inbox-triage.svg`
- `Avatars/archetype-custom-bot.svg`

### 2.5 Onboarding Hero & Optional Surface Wallpapers

| Asset Path | Format & Target Resolution | Purpose |
| :--- | :--- | :--- |
| `Wallpapers/onboarding-hero-dark@2x.png` & `onboarding-hero-light@2x.png` | `1600x1000` PNG/WebP | Replaces `setup-logo.mp4` on the Welcome & BYOK Connection screen |
| `Wallpapers/sidebar-accent-dark@2x.png` & `sidebar-accent-light@2x.png` | `640x240` subtle textured/geometric header plate | Replaces `sidebar-header.mp4` with zero video decoder overhead |
| `Wallpapers/brok-obsidian-grid.png` | `2880x1800` subtle dark editorial backdrop | Replaces `SereinAscii.jpg` (optional Today View / Swarm canvas backdrop) |
| `Wallpapers/brok-daylight-editorial.png` | `2880x1800` subtle warm monochrome light backdrop | Replaces `LakeVillage.jpg` for Light appearance |

### 2.6 UI & Connector Icon Set

- **System & Chrome Actions:** Use native macOS **SF Symbols 5+** (hierarchical/monochrome weights matched to `Geist` stroke weight) or Serein's clean MIT-licensed 1.5px stroke SVGs (`Icons/*.svg`).
- **Retained Engine & Provider Marks (`Icons/`):**
  - `harness-grok.svg` (xAI Grok BYOK)
  - `claude-mark.svg` (Anthropic BYOK)
  - `openai-mark.svg` (OpenAI BYOK)
  - `logo-antigravity.svg` (Antigravity CLI `agy acp`)
  - `harness-opencode.svg` (OpenCode `opencode acp`)
  - Plus SaaS connector marks (`logo-github.svg`, `logo-linear.svg`, `logo-notion.svg`, `logo-slack.svg`, etc.) and cloud compute marks (`place-daytona.svg`, `place-e2b.svg` to be added alongside Daytona).

---

## 3. Workflow When You Share the Brok Bot Logo

Once you drop your logo into the repo (or paste/attach it in chat):
1. Extract exact brand geometry, silhouette, and primary/secondary accent hex tokens into `ThemeTokens` (`Theme.swift`).
2. Generate the complete `.appiconset` / `.icns` squircle suite (Dark + Light + macOS menu bar template SVGs).
3. Generate the 12 multi-agent Swarm archetype SVGs, agent state plates, and dark/light onboarding & wallpaper PNGs matching your logo's visual language.
4. Wire everything into `BrokStageView.swift` and verify contrast ratios (>= 4.5:1 across all `ThemeTokens` planes) via automated theme checks.
