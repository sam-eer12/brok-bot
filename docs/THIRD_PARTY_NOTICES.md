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

Brok Bot adapts the following components and architectural seams from **Serein**:

- Multi-agent team & Swarm Board coordination (`AgentRegistry`, `SwarmBoard`).
- SQLite `WorkLedger` state-machine transitions and crash recovery.
- `StopLadder` process-group escalation (`closeInput -> SIGTERM -> SIGKILL`).
- `ACPSession` JSON-RPC stdio client framing and `OpenCodeDriver` config isolation.
- `ProviderTable` metadata and `ComputerProviderPort` / `BrowserProviderPort` abstraction boundaries.
