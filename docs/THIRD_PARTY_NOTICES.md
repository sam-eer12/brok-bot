# Third-Party Notices

Brok Bot is licensed under the **Apache License, Version 2.0** (see [LICENSE](../LICENSE)).

---

## 1. Nod (`n8n-io/nod`) — Apache License, Version 2.0

Brok Bot ports and adapts architectural designs and backend logic from **Nod**, licensed under the Apache License, Version 2.0:

- 5-area curated owner memory (`about`, `preferences`, `people`, `routines`, `lessons`), `MemoryCurator` owner-message provenance enforcement, and FTS5 `EvidenceSelector` + `HistorySearchTool`.
- Learned procedural skills PII scrubbing (`ProcedureCurator`).
- 40+ BYOK provider registry, unified `ModelEffort` clamping, pre-commit retry & backup model failover, and idempotent `usage.sqlite` cost accounting.
- Monotonic `fence_token` turn-lease fencing (`withTurnLock`).
- `Smart Trust` deterministic action-bound `ApprovalGate`, `<untrusted_data>` fencing, UTC-to-local timestamp annotation, and 150-tool prompt cap (`brok_find_tools` / `brok_call_tool`).
- Background `ProactivityObserver` drafting Trust-gated proposals.

---

## 2. Serein (`Serein-Bot`) — MIT License

```text
MIT License

Copyright (c) 2026 Serein contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Brok Bot's macOS app is a rebranded fork of **Serein**. The following targets are copied from
Serein and modified (renamed `Serein*` to `Brok*`, with Brok's engines wired in):

- `Sources/BrokMac` (from `Sources/Serein`): the whole app interface, from onboarding to the home
  view, chat, assistants and teams, Swarm Board, menus, settings, browser and computer use.
- `Sources/BrokKit` (from `SereinCore`) and `Sources/BrokHarness` (from `SereinEngines`).
- `Sources/BrokBrowserMCP`, `BrokProcessHost`, `BrokAgent`, `BrokMacGuest` and `BrokMacProvision`
  (from Serein's helper targets).

Brok's own core (`BrokCore`, `BrokEngines`) also adapts these Serein designs:

- Multi-agent team & Swarm Board coordination (`AgentRegistry`, `SwarmBoard`).
- SQLite `WorkLedger` state-machine transitions and crash recovery.
- `StopLadder` process-group escalation (`closeInput -> SIGTERM -> SIGKILL`).
- `ACPSession` JSON-RPC stdio client framing and `OpenCodeDriver` config isolation.
- `ProviderTable` metadata and `ComputerProviderPort` / `BrowserProviderPort` abstraction boundaries.

---

## 3. Components bundled with the Brok Bot app

Each license below is shipped in the app under `Contents/Resources/licenses/`.

- **Sparkle** (updates): [licenses/Sparkle-LICENSE.txt](licenses/Sparkle-LICENSE.txt)
- **transcribe.cpp** (on-device dictation): [licenses/transcribe.cpp-LICENSES.txt](licenses/transcribe.cpp-LICENSES.txt)
- **models.dev** catalog (model prices and limits): [licenses/models.dev-MIT.txt](licenses/models.dev-MIT.txt)
- **Zeron** icon set: [licenses/Zeron-MIT.txt](licenses/Zeron-MIT.txt)
- **Apple password manager resources** (password rules): [licenses/Apple-password-manager-resources-MIT.txt](licenses/Apple-password-manager-resources-MIT.txt)
- **ascii-sharks** wallpaper art: [licenses/ascii-sharks-MIT.txt](licenses/ascii-sharks-MIT.txt)
- **terminal-mac**: [licenses/terminal-mac-MIT.txt](licenses/terminal-mac-MIT.txt)
- **arc-cua**: [licenses/arc-cua-MIT.txt](licenses/arc-cua-MIT.txt)
- **OpenBot**: [licenses/OpenBot-MIT.txt](licenses/OpenBot-MIT.txt)
- **OpenMausBot**: [licenses/OpenMausBot-Apache-2.0.txt](licenses/OpenMausBot-Apache-2.0.txt), [licenses/OpenMausBot-NOTICE.txt](licenses/OpenMausBot-NOTICE.txt)
- **Relay**: [licenses/Relay-MIT.txt](licenses/Relay-MIT.txt)
- **jev-ultrafast**: [licenses/jev-ultrafast-MIT.txt](licenses/jev-ultrafast-MIT.txt)
- **ui-sdk**: [licenses/ui-sdk-LICENSE.txt](licenses/ui-sdk-LICENSE.txt)
- **three.js** (kept for attribution of Serein-derived look presets; the WebGL renderer is not bundled): [licenses/three.js-MIT.txt](licenses/three.js-MIT.txt)

### Cua Driver

Brok stages the unmodified Linux arm64 and x86_64 drivers from [cua-driver-rs-v0.53.2](https://github.com/trycua/cua/releases/tag/cua-driver-rs-v0.53.2). The build checks the release checksums and architecture-specific binary pins. Notarized builds also require the upstream workflow signature for each archive.

Cua is MIT licensed, copyright (c) 2025 Cua AI, Inc. The notice is retained at [licenses/Cua-MIT.txt](licenses/Cua-MIT.txt). Beside the binary the app ships the release's own `LICENSE` as `Computer/cua-driver-license.txt` and its `THIRD_PARTY_NOTICES.md`, unchanged, as `Computer/cua-driver-notices.md`; the guest gets both under `/usr/share/doc/cua-driver/`. Both files are pinned by SHA-256 to the release archive's copies.

"Cua" and "Cua Driver" are trademarks of Cua AI, Inc. Brok names the binary Cua Driver only because it is the unmodified release; a modified or rebuilt binary must ship under another name ([Cua's trademark rules](https://github.com/trycua/cua/blob/main/legal/TRADEMARKS.md)). No affiliation with or endorsement by Cua AI, Inc. is implied.

The [bundled Rust dependency notices](../Sources/BrokMac/Computer/cua-driver-crates.md) cover both Linux GNU targets.

`MacOfflineProvisioning` and `MacOfflineSetup` adapt the offline Data-volume provisioning approach and macOS autologin encoding from [Lume's MacOSOfflineSetupPatcher.swift](https://github.com/trycua/cua/blob/9166817485ae53f3966935c13878a8196d79a399/libs/lume/src/Unattended/MacOSOfflineSetupPatcher.swift), MIT licensed, copyright (c) 2025 Cua AI, Inc. No Lume binary or dependency is included.

### llama.cpp

Brok's built-in model runs on the unmodified macOS arm64 `llama-server` and its libraries from [llama.cpp b12919](https://github.com/ggml-org/llama.cpp/releases/tag/b12919). The build checks the release archive against the SHA-256 pinned in `BuiltInModel.Server`. llama.cpp is MIT licensed, copyright (c) 2023-2026 The ggml authors. The notice is retained at [licenses/llama.cpp-MIT.txt](licenses/llama.cpp-MIT.txt).

The model itself is not shipped with the app. It is downloaded, pinned to one revision and one SHA-256, the first time a task needs a model and no provider is set up (see `BuiltInModel`).
