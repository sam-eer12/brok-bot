# Brok Bot — Brand Guidelines & Asset System

> **Core Positioning:** *Your Mac. Your keys.* — An open-source, pure-Swift native macOS personal AI agent and multi-agent swarm workspace with zero telemetry.

![Brok Bot Brand Kit](../assets/brand/brok-bot-brand-kit.png)

---

## 1. Visual Identity & Mascot ("Babbage")

Brok Bot fuses Victorian analytical craft with surgical, local-first macOS engineering:

- **Primary Icon / Mascot:** The rounded white dome character wearing a matte-black bowler hat, dark angled pill eyes, curled handlebar mustache, and a burnished brass-gold monocle with delicate chain ([assets/Icon-iOS-Default-1024@1x.png](../assets/Icon-iOS-Default-1024@1x.png) & [assets/brok-bot-icon.svg](../assets/brok-bot-icon.svg)).
- **Monochrome Mark (`24×24` template):** Reduced bowler hat + eyes + monocle + mustache silhouette designed for crisp rendering at `18pt` in the macOS menu bar (`NSImage.isTemplate = true`) and `20–24pt` in app headers.
- **Wordmark Lockup:** `Brok Bot` set in **Geist SemiBold** (`-2.5%` tracking) accompanied by a signature brass accent period (`#D4A341` on dark / `#B58425` on light).

---

## 2. Color System

Aligned with [`BrokThemeTokens`](../Sources/BrokCore/Support/ThemeTokens.swift):

| Token | Role | Dark Mode | Light Mode |
| :--- | :--- | :---: | :---: |
| **Obsidian / Paper** | Primary canvas & surface | `#121212` | `#FCFCFC` |
| **Sidebar Chrome** | Navigation & secondary surface | `#0E0E0E` | `#F5F5F5` |
| **Primary Ink** | Headings, wordmark, body copy | `#F5F5F5` | `#1C1C1C` |
| **Secondary Ink** | Subtitles, metadata | `#A8A8A8` | `#646464` |
| **Monocle Brass** | Brand signature accent & optical hairlines | `#D4A341` | `#B58425` |
| **Cobalt** | Primary interactive & focus ring accent | `#1E87F6` | `#126FD4` |
| **Ready / Emerald** | Connected / healthy status | `#00BA69` | `#008048` |
| **Warning / Amber** | Approval / attention halo | `#E28600` | `#A35F00` |
| **Danger / Crimson** | Diagnostic / destructive state | `#FF6463` | `#CD2834` |

---

## 3. Typography

Bundled in [`Sources/BrokMac/Fonts/`](../Sources/BrokMac/Fonts/):

- **Primary Sans:** `Geist` (`Regular`, `Medium`, `SemiBold`, `Bold`) — UI chrome, headlines, and wordmark.
- **Monospace:** `Geist Mono` (`Regular`, `Medium`, `SemiBold`) — CLI commands, model identifiers, vault keys, and status pills.

---

## 4. Brand Asset Inventory

### Presentation & Repository Assets
| File | Dimensions / Format | Purpose |
| :--- | :--- | :--- |
| [`assets/brand/brok-bot-brand-kit.png`](../assets/brand/brok-bot-brand-kit.png) | `1152×864` PNG (`3×3` board) | Full brand-guidelines overview board |
| [`assets/brand/brok-bot-social-card.png`](../assets/brand/brok-bot-social-card.png) | `1280×640` PNG (`2:1`) | GitHub Social Preview & README launch hero |
| [`assets/brand/brok-wordmark-dark.png`](../assets/brand/brok-wordmark-dark.png) | `1200×300` PNG (transparent) | High-DPI horizontal wordmark lockup with app icon (dark surfaces) |
| [`assets/brand/brok-wordmark-light.png`](../assets/brand/brok-wordmark-light.png) | `1200×300` PNG (transparent) | High-DPI horizontal wordmark lockup with app icon (light surfaces) |
| [`assets/brand/brok-wordmark-dark.svg`](../assets/brand/brok-wordmark-dark.svg) | `380×88` SVG | Vector horizontal wordmark lockup with app icon (dark surfaces) |
| [`assets/brand/brok-wordmark-light.svg`](../assets/brand/brok-wordmark-light.svg) | `380×88` SVG | Vector horizontal wordmark lockup with app icon (light surfaces) |
| [`.github/assets/brok-mark-dark.svg`](../.github/assets/brok-mark-dark.svg) | `96×96` SVG | Adaptive GitHub README emblem (dark theme) |
| [`.github/assets/brok-mark-light.svg`](../.github/assets/brok-mark-light.svg) | `96×96` SVG | Adaptive GitHub README emblem (light theme) |

### Native macOS App Bundle Assets (`BrokMac`)
| File | Dimensions / Format | Wired In |
| :--- | :--- | :--- |
| [`Sources/BrokMac/Icons/brok-mark.svg`](../Sources/BrokMac/Icons/brok-mark.svg) | `24×24` monochrome SVG | Menu bar idle icon (`RelayPanel.swift`) & `BrokMark` |
| [`Sources/BrokMac/Icons/brok-mark-working.svg`](../Sources/BrokMac/Icons/brok-mark-working.svg) | `24×24` monochrome SVG | Menu bar active-turn icon (`RelayPanel.swift`) |
| [`Sources/BrokMac/Icons/brok-app-icon.svg`](../Sources/BrokMac/Icons/brok-app-icon.svg) | `1000×1000` SVG | Dark app icon (`ComputerSettings.swift`, `Babbage.swift`) |
| [`Sources/BrokMac/Icons/brok-app-icon-light.svg`](../Sources/BrokMac/Icons/brok-app-icon-light.svg) | `1000×1000` SVG | Light-surface app icon (`ComputerSettings.swift`) |
| [`Sources/BrokMac/Wallpapers/onboarding-hero-dark@2x.png`](../Sources/BrokMac/Wallpapers/onboarding-hero-dark@2x.png) | `1600×1000` PNG | Dark-mode Welcome hero plate (`SetupEverything.swift`) |
| [`Sources/BrokMac/Wallpapers/onboarding-hero-light@2x.png`](../Sources/BrokMac/Wallpapers/onboarding-hero-light@2x.png) | `1600×1000` PNG | Light-mode Welcome hero plate (`SetupEverything.swift`) |
| [`Sources/BrokMac/Wallpapers/sidebar-accent-dark@2x.png`](../Sources/BrokMac/Wallpapers/sidebar-accent-dark@2x.png) | `640×240` PNG | Dark-mode sidebar header plate (`HeaderFilm.swift`) |
| [`Sources/BrokMac/Wallpapers/sidebar-accent-light@2x.png`](../Sources/BrokMac/Wallpapers/sidebar-accent-light@2x.png) | `640×240` PNG | Light-mode sidebar header plate (`HeaderFilm.swift`) |
