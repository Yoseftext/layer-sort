# Agent roles and operational readiness

The declarations below are an inventory, not proof of native runtime access. All
13 inherit the user-selected model, declare file reading and messaging and can
request native delegation to their named child types; hooks, active task grants,
capacity and platform approvals remain authoritative. Read-only roles cannot
change files or execute commands; reviewers must receive raw evidence. The
operator creates the task grant; unbound descendants inherit it, not independent
first-action grants. A phone run requires its separate existing device grant.
Skill names below omit the `.agents/skills/` prefix.

| Role | Scope | Skills | Declared technical tools |
| --- | --- | --- | --- |
| layer-sort-lead | Planning, permissions coordination, resources, final decisions | layer-sort-context, godot-gdscript, android-godot-qa, dependency-compatibility, security-review, visual-qa, engineering-quality, bounded-research | commands; no direct file write |
| implementer | Game implementation and tests | layer-sort-context, godot-gdscript, engineering-quality, security-review | file edits, commands |
| creative-director | Game concepts and experience | layer-sort-context, creative-direction, visual-qa | file edits, commands |
| level-engineer | Levels, difficulty and validation | layer-sort-context, level-engineering, godot-gdscript | file edits, commands |
| device-qa | Device testing and evidence | layer-sort-context, android-godot-qa | scoped commands, device grant; no direct file write |
| game-research | Game research and trials | layer-sort-context, bounded-research, dependency-compatibility | file edits, commands |
| agent-platform | Agent platform research and tools | layer-sort-context, agent-platform, dependency-compatibility, security-review | file edits, commands within grant |
| compatibility-repair | Compatibility diagnostics and approved fixes | layer-sort-context, dependency-compatibility, engineering-quality | file edits, commands within grant |
| dependency-auditor | Independent dependency assessment | bounded-research, dependency-compatibility, security-review | read-only; experiments require evidence from an authorized executor |
| engineering-auditor | Engineering assessment | layer-sort-context, engineering-quality, security-review | read-only |
| repo-auditor | Repository and documentation assessment | layer-sort-context, engineering-quality | read-only |
| reviewer | Independent review | layer-sort-context, security-review, android-godot-qa, engineering-quality | read-only |
| visual-auditor | Visual verification | layer-sort-context, visual-qa | read-only |

Tool declarations do not bypass scope rules. Device QA commands are limited by
`agentctl` and a device grant. The implementer requires exact file grants; Git
mutations remain operator-controlled. Platform and compatibility policy or agent
definition changes use the existing operator path. Documentation responsibilities
are shared; no independent documentation-writing role has been demonstrated.
The lead declares eight skills; declaration alone does not establish that all are
loaded or read for every request. These rows do not certify a live run for every
role or full research, recovery, phone or self-improvement cycles.

`tools/device-tests/agentctl capabilities status` may be run within task grant by `agent-platform`, `compatibility-repair`, or `layer-sort-lead` to check Antigravity CLI version/help surface discovery (`state` such as `BASELINE`, `added`/`removed`, and SHA-256 probe evidence) instead of repeating ad-hoc `--help`/`--version` probes; `device-qa`'s `agentctl` scope remains Android device QA. Read-only roles (such as `dependency-auditor` and `reviewer` in `probe_evidence.handoff`) cannot run it and must inspect the raw JSON output when handed off. This discovery output (`verified: false`; help/version exit 0 only) does not verify runtime feature behavior, task grants, hook enforcement, or authorization to enable listed commands, flags, plugins, or MCP servers.

Native `send_message` with reactive wakeup may be used without polling `manage_subagents(Action='list')` for `layer-sort-lead` -> `idle` `agent-platform` continuation (reusing an existing `conversationId` across phases) and for `agent-platform` or `reviewer` -> `layer-sort-lead` delivery of findings, verdicts, and scoped follow-ups; invalid recipient IDs fail explicitly (`not found`). Keep independent review in a separate `reviewer` `conversationId` and pass raw evidence inline or via workspace-local logs (out-of-workspace `transcript.jsonl` paths are denied by pre-tool hooks). Terminate finished children individually with `manage_subagents(Action='kill', ...)` because `idle` state and `send_message` do not release slots and batch `kill` left `agentctl capacity status` reservations held (`used: 2`) in `VISION2-09-PLATFORM-RD`, whereas individual direct-leaf `kill` released slots in `VISION2-0607-REUSE`. By policy, `send_message` never bypasses task grants, hooks, or read-only boundaries; sibling-to-sibling `send_message`, cross-restart continuity, `active` or killed `conversationId` targets, and continuation on other roles remain unverified.

## Operational command routes

For a command-capable role under the active task grant, use the existing
`tools/device-tests/agentctl` entry point from the exact worktree. Select only
what the current decision needs:

| Need | Existing route |
| --- | --- |
| Read named checkpoint and actual worktree state | `tools/device-tests/agentctl checkpoint inspect ID` |
| Inspect the evidence reference and integrity of a known observation | `tools/device-tests/agentctl learn evidence TASK-ID` |
| Find an observation when prior work matters and its ID is unknown | `tools/device-tests/agentctl learn recent CATEGORY` |
| Check available capacity before dispatch or after a verified close | `tools/device-tests/agentctl capacity status` |
| Obtain raw output for an independent read-only review | Authorized executor returns the exact command, exit status, and a scoped evidence reference |

In `agentctl capacity status`, `capacity` includes the lead and `used`
counts child reservations only. `used=0` establishes no held child
reservation; `remaining=0` means there is no slot to dispatch. Verify the
status after each standalone native kill before reusing the slot.

Use a single shell command per native call. The project hook decides whether
the command is permitted. When the needed test has no approved route in the
role and grant, give a command-capable authorized executor or operator the
exact test, affected paths, expected result, and reason for the handoff.
Keep the verification pending until the raw result arrives. Tool discovery
after a denial should answer a specific scope question. Directory sweeps and
alternate interpreter invocations do not establish authorization.


## G5 development routes

Start with the row that answers the assignment. The game starts at
`scenes/navigation/root.tscn` in the Godot project; campaign content lives in
`content/levels`. Consult the active G5 scope in AGENTS.md before changing it.

| Role | Starting points and verification |
| --- | --- |
| implementer | Start at `scripts/application/game_session.gd` and the affected `scripts/domain/` rule, or the matching scene and UI script. Use the existing headless test for the affected rule or scene. |
| level-engineer | Read `scripts/application/level_loader.gd`, the affected level JSON, and `tests/campaign/solutions.json`. For Circuit, use `tools/content/circuit_solver.gd` and `tests/g5/puzzle_validator_test.gd`. For Classic, use the supported scope in `tools/content/verify_campaign.py`. |
| creative-director and visual-auditor | Review the affected `scenes/` and `scripts/presentation/` assets or an authorized capture. Use the local Circuit visual fixture when relevant; visual behavior still needs actual visual evidence. |
| game-research | Use a bounded question about an affected level, rule or tool. Reuse prior Classic and Circuit proofs within their respective coverage and inspect only new evidence that can change the decision. |
| reviewer and engineering-auditor | Compare the affected files with the raw headless-test output and evidence from the executor. Record separately what was reviewed and what was executed. |
| device-qa | Android export and install readiness starts at `export_presets.cfg`, `.github/workflows/android-build-g3b.yml` and the existing `tools/device-tests/agentctl` entry point. Device operations require the separate approved device scope. |

An authorized command-capable role can run
`godot --headless --path . --script res://tests/g5/puzzle_validator_test.gd`
with the local Godot project class cache available. Report solver `UNKNOWN`
when a budget expires, and hand off unsupported verification under the
operational command routes above.
