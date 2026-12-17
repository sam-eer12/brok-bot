# Contributing to Brok Bot

Thank you for your interest in contributing to **Brok Bot**! We welcome bug
reports, feature proposals, documentation improvements, tests, and code
contributions.

By participating in this project, you agree to abide by our
[Code of Conduct](CODE_OF_CONDUCT.md).

---

## Ways to Contribute

- **Report bugs:** Open an issue with your macOS version, Brok Bot version,
  steps to reproduce, expected vs. actual behavior, and any relevant logs (with
  secrets redacted).
- **Suggest improvements:** Open an issue describing the use case and proposed
  behavior before starting large changes so we can align on design and scope.
- **Submit pull requests:** Fix bugs, add tests, improve UI/accessibility, or
  implement features on a focused branch.
- **Security reports:** Please do **not** open a public issue for security
  vulnerabilities. See our [Security Policy](SECURITY.md) and report issues
  privately via
  [GitHub Security Advisories](https://github.com/sam-eer12/brok-bot/security/advisories/new).

---

## Development Prerequisites

- **macOS 14.0+** (Sonoma or later; Apple Silicon or Intel)
- **Xcode 26.6+** and **Swift 6.0+** (CI verifies both Xcode 26.6 and Xcode 27.2)
- **Python 3** (used for repository guards and mascot/icon generation scripts)

---

## Getting Started

1. Fork the repository and clone your fork:
   ```bash
   git clone https://github.com/<your-username>/brok-bot.git
   cd brok-bot
   ```
2. Create a descriptive branch from `main`:
   ```bash
   git checkout -b fix/short-description
   # or
   git checkout -b feat/short-description
   ```
3. Make your changes and run the local verification suite below before opening a
   pull request.

---

## Architecture & Repository Rules

Brok Bot is a Swift 6.0 multi-target package (`Package.swift`) with strict
layering and privacy invariants enforced automatically in CI:

- **Strict Swift 6 concurrency:** Every target compiles in Swift 6 language mode
  with complete concurrency checking. Keep code compatible with both Xcode 26.6
  (Swift 6.3.3) and Xcode 27.2.
- **Domain/UI separation:** `Sources/BrokCore` and `Sources/BrokEngines` must
  **never** import `AppKit`, `SwiftUI`, or `WebKit`.
- **Zero telemetry:** Do not add analytics SDKs, vendor telemetry endpoints, or
  hidden network calls.
- **Privacy & Trust Gate:** API keys and saved credentials stay in macOS
  Keychain and must never be written to prompts, logs, or child environments.
  Untrusted web/email content must never persist directly into curated memory.
- **Generated assets:** If you modify mascot or icon source files in `assets/`,
  regenerate the derived layers and icons and commit the result:
  ```bash
  python3 scripts/split_mascot.py
  ```

---

## Local Verification Checklist

Before opening a pull request, run the same checks that GitHub Actions runs in
[`.github/workflows/ci.yml`](.github/workflows/ci.yml):

```bash
# 1. Repository architecture, asset, and privacy guards
python3 scripts/verify_package.py

# 2. Build all targets and tests
swift build --build-tests

# 3. Run the Swift Testing suite
swift test --parallel

# 4. Run the assistant orchestrator regression check
BROK_ONLY=noQueue "$(swift build --show-bin-path)/Brok Bot" --verify-assistant-core
```

If your change affects app packaging, resources, or helper executables, also
verify the release bundle:

```bash
./scripts/build.sh
python3 scripts/verify_package.py --app dist/Brok.app
```

---

## Commit & Pull Request Guidelines

- **Commit messages:** Follow [Conventional Commits](https://www.conventionalcommits.org/)
  where possible, e.g.:
  - `feat(swarm): add board filter shortcut`
  - `fix(browser): handle closed tab during takeover`
  - `test(harness): add checkpoint cache regression test`
  - `docs: clarify Keychain setup in README`
- **Focused PRs:** Keep each pull request scoped to a single fix or feature.
- **Tests:** Add or update unit/regression tests for behavioral changes and bug
  fixes.
- **PR description:** Summarize what changed, why, and how you verified it
  (include screenshots for UI changes).

---

## License

By contributing to Brok Bot, you agree that your contributions will be licensed
under the **Apache License, Version 2.0**. See [LICENSE](LICENSE) and
[NOTICE](NOTICE) for details.
