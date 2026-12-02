---
name: bounded-research
description: Evaluate a specific game or agent capability with traceable evidence, no additional spending, and a clear stopping condition.
---

# Bounded research

Start with the question, affected task, expected benefit, budget and stopping
condition. When an independent subtask already has enough context, an allowed
delegate and available capacity, delegate it before broad discovery and work
on the complementary part in parallel. Delegate only when useful; use the
task-specific files and stop once the question is answered. Check the current
project and native tools first. Compare the
existing approach with relevant free/local alternatives, including adaptation
or a small custom solution. Prefer official sources and primary research;
record version, date, license, cost, ARM64/Android/PRoot or Godot fit where
relevant, permissions, security, maintenance, resources and limitations.

Propose a small isolated, repeatable experiment with input, metric, acceptance
criterion, fallback and rollback; record actual output separately from claims.
Treat unavailable evidence as UNVERIFIED, not proof. Report negative results so
research is not repeated without cause. Do not enable billing, purchase credits,
install or enable tools, or grant permissions merely because research suggests
them. Follow the active task grant and `dependency-compatibility` for any
candidate dependency. Do not let optional research block the main task.

## Bound discovery before execution

State one answerable question, one measurable acceptance condition and the
smallest evidence set before discovery. If the supplied evidence answers the
question, stop reading and compare the alternatives. Do not widen into CI,
repository inventories or unrelated implementation details without explaining
the specific unanswered dependency to the parent. After a denied command,
use its stated supported form once or report the barrier; do not explore
around the denial. A proposal must say whether it was tried, rejected or left
unverified, rather than extending research indefinitely.

## Reuse and close the research loop

Use the existing learning store and task ledger, not a new database. Before
starting, the lead checks `agentctl learn recent game` or `agentctl learn
recent agents`, as appropriate. A matching prior observation is a lead to
inspect, not a reason to trust its claim or rerun an unchanged experiment.
Assign a unique task ID and retain the actual test output in a project-local
evidence file. The lead records the result using `agentctl learn record` and
checks `agentctl learn evidence TASK-ID` before passing the finding to a
recipient. Its observation note and integrity result are returned together.

For consequential proposals, give the independent reviewer the question,
alternatives, exact code/CLI identity, evidence, measured result and rollback.
The reviewer returns findings separately. The lead records its decision
(accept, reject, defer, or request more evidence) with the test and review
references in the existing project documentation. An accepted result may
become a small version-controlled update to an existing skill, tool or
inventory through the authorized implementation path. Give the recipient a
usage example and ask it to demonstrate use when relevant; a documentation
change alone is not evidence of successful distribution. Keep failures and
deferred findings discoverable so they need not be investigated again unless
the relevant inputs change. Do not change any grant, install a dependency, or
enable billing based on an observation or a written decision alone.
