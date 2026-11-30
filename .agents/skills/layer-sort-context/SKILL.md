---
name: layer-sort-context
description: Load Layer Sort's controlling documents, current owner-authorized scope, Git safety rules, and project architecture before any repository task.
---

# Layer Sort Context

Use the task's supplied, current project context first. Apply repository-root
`AGENTS.md` and the controlling decisions below. Read `docs/current/00-START-HERE.md`,
the relevant sections of the project documents, and applicable ADRs when needed
to resolve the current task; follow AGENTS.md reading order, including
`docs/current/04-AGENT-OPERATIONS.md` for G1.5 agent work. Reuse current
verified context and do not reload unrelated guidance. Check branch,
HEAD or worktree when the task depends on their state, and check a PR only for
PR work. Historical notes alone do not establish current state. Do not inspect
phone or device status unless the task actually requires it.

## Authority

- Root `AGENTS.md` defines operating constraints.
- `docs/current/00-START-HERE.md` is the active project entry point.
- The latest owner-approved ADR controls decisions within its scope.
- Other active specifications conform to those sources.
- Archive documents and dated reports are historical evidence.

Do not silently reconcile conflicts. Report them and stop if authority is ambiguous.

## Known drift

At kit creation, root `README.md` still describes the older PR15 checkpoint, while root `AGENTS.md` and `docs/current/00-START-HERE.md` describe G5-Final P2 and Draft PR19. The ADR-0006 reconciliation paragraphs in `docs/current/04-AGENT-OPERATIONS.md` and `05-QA-TEST-CATALOG.md` are also stale relative to the current entry point. Do not use those stale paragraphs as current authorization and do not rewrite them without a separate task.

## Scope discipline

The current game-code authorization recorded in root `AGENTS.md` is the bounded G5-Final P2 HUD/board/Circuit presentation/original-audio slice. It does not authorize a merge, main modification, G6, production release, menu/map redesign, external assets, new dependencies, signing changes, or device-service changes.

A request to configure this workspace agent kit does not authorize unrelated game-code or CI changes.
