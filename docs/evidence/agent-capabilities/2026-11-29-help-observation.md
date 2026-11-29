# Antigravity CLI help observation — 2026-11-29

This is a read-only local observation, not a compatibility, security, feature
behavior, or distribution approval. No model, subagent, plugin, or phone was run.
The installed executable was run directly, outside the guarded session capture
path. Its matching hashes before and after do not prove descriptor pinning.

- Executable: `/root/.local/bin/agy`.
- SHA-256 immediately before and after: `7d077f7953c1f80d3fe3cac6c491c5c389bde3d05f8b3fc71b1a3f7e7f6a9cef`.
- `/usr/bin/timeout 20s /root/.local/bin/agy --version`: exit 0, stdout `1.5.16`.
- `/usr/bin/timeout 20s /root/.local/bin/agy --help`: exit 0; stdout 0 bytes; stderr 3443 bytes, SHA-256 `ce786669ed163e82508a7b2d36196e416093149f9a8e0436c2068c9e99740e89`.
- One line in help: `--agent                         Agent for the current CLI session`.

A separate local handoff rehearsal used the observed help as input and a
**synthetic** earlier baseline containing only `--agent` with an artificial
fingerprint of 64 `a` characters. `capability_watch.reconcile` returned
`PENDING_REVIEW`, 36 added candidates and `verified: false`; the actual
`tools/device-tests/agentctl schedule active main P1 no 30 pending research P3 no 20`
returned a notice with the observed fingerprint and version, 30 displayed names,
`added_count: 36`, and `verified: false`. The synthetic state was removed after
the rehearsal. This does not show that any option was newly introduced. A
scheduler admission is only advice; it did not launch the research task.

A dependency-auditor can use this observation to begin research. Actual feature
behavior requires a separate bounded trial, followed by independent review and
an agent-platform distribution proposal tied to the same fingerprint. No such
trial, independent review, or distribution is claimed here.
