# On-demand scheduling advice

`tools/agents/schedule_tasks.py` is a small cooperative admission helper for a lead using native Antigravity task operations. It does not launch, stop, monitor, queue, reserve or lock anything. It reads the existing local resource snapshot on demand and attempts to save the supplied inventory as a local checkpoint. A decision is valid only for the supplied inventory and snapshot; collect fresh state before launching. Output is advice, not a permission grant, and is not proof that a native agent, model quota, phone or resource is available. Honor all existing policy and permission checks. Phone work must still use the existing `agentctl` device-session lock and grants; this helper's phone claim never replaces that lock. Native runtime enforcement and integrations are not established by these tests.

## Request

For a lead without a JSON encoder, plain arguments need no shell quoting:

```sh
tools/device-tests/agentctl schedule active main P1 no 30 pending research P3 no 20
```

Records are `active ID PRIORITY yes|no MINUTES` or `pending ID PRIORITY yes|no MINUTES`, `write TASK_ID WORKTREE RELATIVE_PATH`, `depends TASK_ID DEPENDENCY_ID`, `done COMPLETED_ID`, and `stop`. `yes` means phone mutation. Declare a task before its `write` or `depends` records. Example: append `write research feature-tree src/game.gd depends research prepare done prepare`. Through the agent Hook this requires an active task grant and is limited to 59 inventory words. All words use only ASCII letters, numbers, `_`, `-`, `.` and `/`; the whole token sequence is limited to 1,400 characters and 256 words. The same validation rules below apply. The `--tokens` and `--request` forms are mutually exclusive.

Use `python3 -I tools/agents/schedule_tasks.py --request TOKEN`, where TOKEN is unpadded canonical URL-safe base64 of UTF-8 JSON, at most 1,400 characters. For example, encode a compact JSON request with `base64.urlsafe_b64encode(json.dumps(request, separators=(',', ':')).encode()).decode().rstrip('=')`. There is no model choice, network request, phone access, shell execution, background process or extra service.

The JSON object has exactly these fields:

```json
{"active":[{"id":"main","priority":"P1","phone_mutation":false,"writes":[],"depends_on":[],"minutes":30}],"pending":[{"id":"research","priority":"P3","phone_mutation":false,"writes":[],"depends_on":[],"minutes":20}],"completed":[],"stop":false}
```

All six task fields are required. IDs and worktree names use ASCII letters, digits, `_` or `-` (first character alphanumeric, max 64). `priority` is P1 (main), P2 (required support), P3 (optional support), or P4 (backlog). `minutes` is a declared bounded duration from 1 to 240; the native task owner must actually apply its own timeout or stop it. `phone_mutation` identifies a task that may change the phone. `writes` contains claims `worktree-name:relative/path`; use the same worktree name consistently for the same actual tree, with slash-separated normalized path components made from letters, numbers, `.`, `_`, and `-`. Claims conflict when equal or when one is an ancestor of the other in the same named worktree. IDs must be unique across active, pending and completed; each list holds at most 64 entries, each task has at most 32 writes and 32 dependencies. `completed` lists successfully completed prerequisite IDs; unknown, failed, or unfinished dependencies stay out. The caller must supply an accurate complete inventory, including any child tasks against the same budget.

## Reading a decision

The JSON response has `status: ADVISORY`, `capacity_including_main`, ordered `admitted` IDs, a `deferred` reason per deferred ID, `pause_candidates`, and `unknowns`. Nonzero exit and `status: FAIL` mean invalid input. P1 precedes P2 then P3; equal priorities retain input order. One slot is reserved for P1 if none is active or admitted. P4 remains backlog. Dependencies require completed IDs. Active or newly admitted phone mutations and overlapping writes block conflicting candidates. Active work is never killed or demoted: on pressure, P3 IDs in `pause_candidates` are suggestions only, and may be fewer than necessary; checkpoint or reconcile safely before stopping through native controls. `stop: true` prevents all new admissions; the operator must stop affected work and reconcile side effects through the native runtime. It does not itself cancel work.

When a task completes, the caller removes it from `active`, adds its ID to `completed` only on successful completion, and calls again. Failed tasks leave dependents deferred. Run new snapshots when the state materially changes, not in a permanent polling loop. If the snapshot fails or its capacity is invalid, the helper exposes `resource_advisory` in `unknowns` and conservatively permits only the reserved main slot. Unknown telemetry, including model quota, network and phone state, is never inferred as healthy. The snapshot's thresholds are existing advisory heuristics, not calibrated phone limits. It does not establish hysteresis or automatic capacity increases: the lead decides when stability and backlog justify changing behavior. The decision does not inspect actual process counts, shared files, external phone sessions, model limits, or native agent statuses, so incomplete or stale inventories can produce unsafe recommendations.

Run the focused checks with `python3 -m unittest discover -s tests -p 'test_schedule_tasks.py' -v`. The caller must separately verify its native task and phone controls; there has been no native runtime or phone E2E test for this helper.

During guarded agent sessions a private background sampler refreshes local resource advice every 15 seconds. The scheduler accepts a private sample at most 45 seconds old and otherwise reads resources directly. The sampler ends with the session. It does not inspect native task state, stop or start agents, or enforce its recommendation.

The guarded session also has a conservative admission limit: `agentctl capacity status` or `agentctl capacity set N` (1..16 including the lead). An accepted native subagent invocation reserves a slot, including failed or finished children. A tracked native kill with verified transcript evidence may release a uniquely identified direct child leaf, including a nested child verified by its own parent. Untracked or uncertain cases remain reserved until session end. An idle response alone does not free a slot, and this is not a live task counter. Both each `invoke_subagent` and each single-target `manage_subagents(Action='kill', ...)` call must be the only tool call in its own model step (never batch with other tools or multiple IDs, because planner `tool_calls` and `GENERIC` results can lack IDs and multi-call order cannot be trusted; concurrent calls in the same model step may remain reserved). After a kill completes, verify `tools/device-tests/agentctl capacity status` in a separate subsequent step before reusing the slot rather than assuming release from an empty active list or kill output alone. Nested release has local tests but requires live acceptance. A changed cap cannot be less than the lead plus already reserved slots. Capacity changes are limited by the native hook conversation ID to the first conversation that admitted an agent or set capacity. Other child permissions still inherit the parent grant.

For each admission, a private fresh resource sample can lower the effective limit below the configured capacity. A missing or stale sample falls back to the configured capacity. When the process memory limit is unknown, the resource adviser allows at most three total tasks only if host available memory is at least 2 GiB and 25% of host total, at least three CPUs are visible, and load is known and below 0.9 per CPU. Otherwise the cap is two or lower. Host memory does not prove process or cgroup headroom; this is a bounded heuristic, not a safety guarantee. All observed pressure thresholds still apply. This prevents new admissions under pressure but does not automatically stop running work.

## Checkpoint and manual recovery

Each successful scheduler decision attempts to atomically save the validated supplied inventory as the automatic checkpoint. The response includes `checkpoint.status` as `SAVED` or `UNAVAILABLE`; persistence failures and a busy writer do not change the scheduling recommendation. Inspect it with `tools/device-tests/agentctl checkpoint automatic status`. This is the last successfully published inventory, not a live task status. Concurrent requests are serialized with a nonblocking lock; a request that cannot acquire it skips saving, and scheduling calls need not complete in the same order as snapshots are published. A crash before publication leaves the previous snapshot; a crash may also leave an unused private temporary file. After a failed save, a crash, or concurrent scheduling, the automatic checkpoint may be stale or missing. A `SAVED` response only describes the write at that moment; a later request can replace it. The file is advisory and all contents are unverified claims. No automatic resume or task execution occurs. The automatic snapshot is separate from manually named checkpoints, including one named `latest`.

Save the current inventory before a planned pause when possible; the lead can use the same bounded tokens through the existing wrapper:

```sh
tools/device-tests/agentctl checkpoint save pause-01 active WORK-1 P2 no 10 pending WORK-2 P3 no 5 depends WORK-2 WORK-1
tools/device-tests/agentctl checkpoint inspect pause-01
python3 tools/agents/learning_store.py recent agents
```

`save` also accepts the scheduler's `--request` base64url inventory. Each checkpoint is a new, private local file under `.runtime/agent-evidence/checkpoints/`; IDs cannot be reused. It captures the claimed inventory, repository HEAD and capture time. `inspect` preserves `stop`, pending work, dependencies and completed claims and identifies every formerly active task as unresolved. A changed HEAD also requires reconciliation. The output is advisory and never starts, stops, resumes, or grants access to any task. Even with no active tasks or a matching HEAD, review task state, working-tree changes and side effects before manually scheduling anything. A checkpoint does not prove that a process stopped, a side effect did or did not happen, an inventory is current, or a completed task passed. Reconcile the native task state and external effects first; do not repeat uncertain work. If appropriate, close the old grant and prepare a fresh task through the existing guard workflow, subject to its normal checks. Read the learning store separately for context: entries remain unverified claims, not proof or automatic authorization. Pending tasks may also have started after capture; reconcile their current state before rescheduling. Checkpoints belong to the originating worktree: inspect them there under a fresh grant, or have the operator review and transfer context into the replacement worktree. Inspection reports the current worktree as CLEAN, DIRTY or UNKNOWN according to read-only Git status, without exposing paths. DIRTY and UNKNOWN require reconciliation; CLEAN means only Git-reported clean and never authorizes replay. This is the current state, not a comparison to the capture. Ignored files, index flags such as assume-unchanged or skip-worktree, other worktrees and external side effects remain unknown. The checkpoint is local state, not a tamper-proof audit record.

## Capability research handoff

When a private capability scan reports changes, scheduling advice includes a
`capability_notice` with the observed CLI SHA-256 fingerprint, version, candidate
names, and total counts. The notice contains at most 30 names per list; use
`tools/device-tests/agentctl capabilities status` for the complete observation.
A notice without a valid fingerprint is suppressed. Copy the fingerprint and
version with the candidate when asking dependency-auditor to investigate, and
provide the same identity and the actual trial evidence to agent-platform and
the independent reviewer. Before proposing distribution, compare the current
status fingerprint with the trial's fingerprint; an update requires a fresh
assessment. Help discovery and the notice are unverified, do not execute a trial
and do not enable or distribute a capability. The existing roles and task grants
continue to govern any trial or change.


The guarded background scan also records `probe_evidence` in capability status
when the pinned CLI's `--version` and `--help` commands exit successfully, the
version is nonempty, and the help contains recognized names. `PASS` in that
object applies only to these checks. Its SHA-256 values cover the UTF-8 text
parsed by the watcher: version stdout, and help stdout plus a newline plus help
stderr. These are not hashes of raw separate streams. The object records the CLI
fingerprint and identifies the dependency-auditor, agent-platform and reviewer
as handoff recipients; it does not deliver a message or make a decision. Compare
the current pinned fingerprint to the evidence before using it. The private
status file is an observation, not tamper-proof independent attestation. An
existing observation without probe evidence is re-scanned on the next guarded
session; failed probes leave the prior observation in place, so status may be
stale and must not be treated as a current successful scan. No help flag's
behavior is tested, and no capability is accepted or activated automatically.

The lead can prepare a stopped request from a checkpoint through the guarded entrypoint:
`tools/device-tests/agentctl checkpoint reconcile --automatic --done TASK1 --retry TASK2 --blocked TASK3`
(or use a named checkpoint instead of `--automatic`). Classify every recorded ID once.
The result executes nothing and reports unverified decisions; inspect external effects
and save the reconciliation output, including blocked tasks, before any rescheduling.

## Unattended handoff and inconclusive recovery

- **Missing acknowledgments & premature closure**: An intermediate `send_message` delivery or reactive wakeup does not prove a specialist's final turn or independent review is complete, and an idle state or parent exit does not confirm child completion or release capacity slots. Wait for the specialist's final completion or verdict, pass raw evidence inline or via workspace-relative paths (out-of-workspace `transcript.jsonl` reads are blocked by pre-tool hooks), and never record a `PASS` learning entry for a pending or unverified review (preserve `UNKNOWN` or keep the task unresolved).
- **Inconclusive tool results & timeouts**: When a tool, probe, or compatibility check returns `timeout` or `UNKNOWN` (for example `COMPATIBILITY_UNKNOWN`, `ACTIVE_NEGATIVE_PROBES_UNKNOWN`, `automaticRepairEligible: false`, or a launcher/policy/test fingerprint change), treat the result as inconclusive (`UNKNOWN`). Do not infer healthy status, blindly retry non-idempotent actions, or trigger automatic self-repair; route the raw diagnostics for manual operator or specialist review.
- **Interrupted handoff recovery & `learn record` retry**: After an interruption (such as a supervisor exit before final handoff), inspect the checkpoint and query `tools/device-tests/agentctl learn evidence <TASK_ID>` and `learn recent`, then independently inspect the referenced workspace-relative evidence file and worktree/external state (`UNCHANGED` is only a local baseline match and `UNVERIFIED_CLAIM`). Exact `learn record` retries return the original row idempotently only when the workspace-relative evidence resolves to a non-null SHA-256 digest and all fields (`task`, `category`, `status`, `evidence_ref`, `note`, `verification`, `evidence_sha256`) match; missing or null digests or conflicting fields fail (`conflicting learning record for task ID; inspect the original evidence`) and require manual reconciliation rather than overwriting. Classify every captured ID via `agentctl checkpoint reconcile` into a paused (`stop: true`) request before continuing dependent tasks.
