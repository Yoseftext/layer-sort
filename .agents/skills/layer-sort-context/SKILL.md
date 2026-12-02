---
name: layer-sort-context
description: Resolve Layer Sort authority, scope, and Git rules from the task brief and the relevant controlling material.
---

# Layer Sort Context

Use the task's supplied, current project context first. Apply repository-root
`AGENTS.md` and the controlling decisions below. Read `docs/current/00-START-HERE.md`,
the relevant sections of the project documents, and applicable ADRs when needed
to resolve an actual question. Follow the task handoff and reading order in
`AGENTS.md`. When a brief lacks an executable verification route, consult the
command routes in `tools/agents/ROLE_MATRIX.md`. Reuse current verified
context, and load the relevant skill body for the task at hand. Check branch,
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

## Native conversation lifecycle

Reuse an existing idle specialist conversation with `send_message` for related
phases within the current session; keep independent review in its own conversation.
Send scoped evidence and results through native messages rather than polling.
For verifiable capacity release, invoke `manage_subagents` with `Action: kill`
and exactly one child ID as the ONLY tool call in that model step. Wait for its
result, then call `agentctl capacity status` in a subsequent step before reusing
the slot. Also launch `invoke_subagent` as a standalone tool call when its slot
will need recycling. The current transcript format has no result-to-call IDs;
multi-tool steps, ambiguous evidence and unknown descendants stay reserved.
A zero-active list alone never establishes reservation release. This workflow
neither grants new permissions nor resumes work across sessions or restarts.
