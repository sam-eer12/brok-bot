---
name: Code Review Swarm
description: Multi-agent parallel code review workflow across correctness, concurrency safety, and test coverage.
---

# Code Review Swarm

1. Partition the diff into independent review lenses: correctness/edge cases, concurrency/security invariants, and test coverage.
2. Assign each lens to a dedicated Swarm agent on the Swarm Board using isolated git worktrees when edits are needed.
3. Require concrete file-and-line citations for every finding before posting a consolidated `@brok-main` summary.
4. Gate any external commits (`git push`, PR comment, issue creation) through Smart Trust approval.
