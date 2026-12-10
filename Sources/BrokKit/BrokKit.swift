/// BrokKit umbrella module: re-exports foundational low-level support utilities (`BrokKitSupport`)
/// and organizes the app shell's domain logic into cohesive submodules:
///
/// - `Agents`: agent access, file guard, history, privacy, external sessions, staffing
/// - `Assistants`: assistant board, lifecycle, teams, tools, bot look, workroom
/// - `Browser`: page reading/context, cookies/import, tabs, site permissions, omnibox
/// - `Chat`: chat registry, turns, replies, message queue, drafts, transcripts
/// - `Computer`: local/VM/hosted/SSH computers, Cua/E2B/Daytona wires, macOS guest
/// - `Connections`: MCP, plugins, OAuth, native app connections, app import
/// - `Core`: library storage, transport, shell execution, tables, UI tree
/// - `Harness`: CLI drivers, model catalog/registry/routing, provider table, usage
/// - `Memory`: memory store/tools, semantic index, recall, sessions, research
/// - `Projects`: git turn snapshots, edit tracking, project discovery, task worktrees
/// - `Relay`: autonomous relay, routines, schedules, cron, work ledger, personal goals
/// - `Runs`: run logs, steering, tool schemas/groups/turns, step budgets, handoff
/// - `Swarm`: swarm orchestration, shared board, prompts, side seats
/// - `Trust`: approval door/gate/levels, autonomy dial, secret vault, untrusted fencing
/// - `UI`: theme tokens, onboarding, setup flow, settings, chrome
/// - `Voice`: voice routing, speech model, wake phrase, call voice
@_exported import BrokKitSupport
