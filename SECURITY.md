# Security Policy

Brok Bot is a local-first native macOS AI agent and multi-agent workspace. We
take the security of user credentials, local data, and execution boundaries
seriously and appreciate responsible disclosure from the community.

## Supported Versions

Only the latest `1.0.x` release and the `main` branch receive security fixes:

| Version | Supported |
| --- | --- |
| `1.0.x` (`main`) | :white_check_mark: |
| `< 1.0.0` | :x: |

## Reporting a Vulnerability

Please **do not** open a public GitHub issue, pull request, or discussion for
security vulnerabilities.

Report vulnerabilities privately through
**[GitHub Security Advisories](https://github.com/sam-eer12/brok-bot/security/advisories/new)**.

To help the maintainer (`@sam-eer12`) reproduce and resolve the issue quickly,
please include:

- **Version & environment:** Brok Bot version (from `VERSION` or the About
  window) or commit SHA if built from source, plus your macOS version.
- **Affected component:** The target or area involved (for example, `BrokCore`,
  `BrokKit`, `BrokBrowserMCP`, `BrokProcessHost`, `BrokMac`, or `web/`).
- **Reproduction steps:** Clear steps, a minimal proof of concept, or trigger
  payloads. Please redact any personal API keys, tokens, or credentials.
- **Impact & mitigation:** What security boundary is bypassed, potential impact,
  and any suggested fix or workaround if known.

## Disclosure & Response Process

- Keep all technical details inside the private GitHub Security Advisory thread
  until a fix is available.
- The maintainer will review the report in the private advisory thread, confirm
  reproducibility, and coordinate a patch, release, and advisory publication
  timeline before public disclosure.
- Reporters will be credited in the published advisory unless anonymity is
  requested.

## Security Model & Scope

Brok Bot enforces deterministic boundaries between untrusted inputs, stored
credentials, and external side effects:

- **Trust & Vault Gate (`Sources/BrokCore/TrustAndVault/`):**
  - API keys and saved credentials are stored in macOS Keychain
    (`com.brokbot.mac.vault` with device-only accessibility) and scrubbed from
    logs, errors, and transcripts via `SecretRedactor`.
  - Sensitive operations (`.externalCommit`, `.paymentOrDestructiveHost`, and
    non-read-only actions in `.askEveryStep` mode) require single-use approvals
    bound via SHA-256 to `toolName + canonicalJSON(arguments)` (`ApprovalGate`).
  - Untrusted web, email, MCP, and file payloads are wrapped in
    `<untrusted_data>` delimiters (`UntrustedDataFencing`), and the Memory
    Curator prevents untrusted payloads from persisting directly into owner
    memory.
- **Process & Execution Isolation:**
  - Optional ACP coding harnesses (`opencode`, `agy`) run under macOS
    `sandbox-exec` confinement.
  - Computer-use environments isolate execution (Linux VM via
    `Virtualization.framework`, Virtual macOS Guest, Docker, and opt-in macOS
    Host Desktop gated by approval).
- **Zero Telemetry & Release Integrity:**
  - Brok Bot collects no telemetry (`scripts/verify_package.py` enforces
    telemetry boundaries).
  - Release artifacts on GitHub Releases include `SHA256SUMS.txt` so downloads
    can be verified before installation.

### In Scope

- Approval Gate / Trust Gate bypasses or single-use digest replay or tampering
- Exposure of Keychain credentials or secrets in LLM prompts, logs, transcripts,
  or child process environments
- Prompt-injection or untrusted-data fencing bypasses enabling unauthorized
  memory persistence or unapproved external side effects
- Sandbox escapes or local IPC/subprocess boundary flaws (`BrokProcessHost`,
  `BrokBrowserMCP`, `BrokMacGuest`, or VM/harness bridges)
- Update verification bypasses or vulnerabilities in the `web/` site

### Out of Scope

- Model hallucinations or unwanted outputs from third-party LLM providers or
  user-configured MCP servers that do not bypass Brok Bot's approval or
  isolation boundaries
- Attacks requiring physical access to an already unlocked Mac or an already
  compromised host administrator/root session
- Consequences of intentionally selecting `allowAll` autonomy mode or explicitly
  approving a destructive action without a security boundary bypass

## Safe Harbor

We support good-faith security research conducted against your own devices and
accounts. Please avoid accessing or modifying other users' data, disrupting
third-party services, or publicly disclosing unpatched issues prior to
coordinated release.
