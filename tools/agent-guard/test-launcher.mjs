import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { test } from "node:test";
import { createFixture, launcher } from "./fakes/create-fixture.mjs";
import { WORKSPACE_HOOK_COMMAND, verifySnapshot, godotBin, freezeCli, verifyFrozenCli, approvedCli, releaseFrozenCli } from "./runtime-config.mjs";

const MODULE_DIR = path.dirname(fileURLToPath(import.meta.url));
const SOURCE_DIR_FILE = path.join(MODULE_DIR, "test-source-dir");
const sourceDir = fs.existsSync(SOURCE_DIR_FILE)
  ? fs.readFileSync(SOURCE_DIR_FILE, "utf8").trim()
  : path.dirname(launcher);

test("launcher disables Antigravity automatic updates for the session", () => {
  const fixture = createFixture();
  const result = fixture.run('if (process.env.AGY_CLI_DISABLE_AUTO_UPDATE !== "true") process.exit(42)');
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /GUARD_OK/);
});

test("launcher starts a scoped repair only for an eligible incompatibility", () => {
  for (const [diagnosis, child, shouldRun] of [
    ["unknown", "0", true],
    ["identity", "0", true],
    ["network", "0", false],
    ["unknown", "1", false]
  ]) {
    const fixture = createFixture();
    const log = path.join(fixture.base, "repair-call.json");
    const result = fixture.runArgs(["--model", "gemini-user-choice", "-p", "private prompt"], {
      env: { TEST_CLI_VERSION: "unknown", TEST_COMPAT_DIAGNOSIS: diagnosis,
        TEST_REPAIR_LOG: log, SAFE_AGY_REPAIR_CHILD: child, SAFE_AGY_AUTO_REPAIR: "1" }
    });
    assert.equal(result.status, 3, result.stderr);
    assert.equal(fs.existsSync(log), shouldRun);
    if (shouldRun) {
      const args = JSON.parse(fs.readFileSync(log, "utf8"));
      assert.deepEqual(args.slice(-2), ["--model", "gemini-user-choice"]);
      assert.ok(!args.includes("private prompt"));
    }
  }
});

test("before-state failure prevents agent execution and closes the grant", () => {
  const f = createFixture();
  fs.writeFileSync(path.join(f.root, "bad\nname"), "existing");
  const r = f.run('require("fs").writeFileSync("ran","yes")');
  assert.equal(r.status, 3, r.stderr);
  assert.equal(fs.existsSync(path.join(f.root, "ran")), false);
  assert.equal(fs.existsSync(path.join(f.pin, "REVOKED")), true);
  assert.doesNotMatch(r.stdout, /GUARD_OK/);
});

test("after-state failure never reports successful verification", () => {
  const f = createFixture(), r = f.run('require("fs").writeFileSync("bad\\nname","new")');
  assert.equal(r.status, 3, r.stderr);
  assert.match(r.stderr, /after-state collection failed/);
  assert.doesNotMatch(r.stdout, /GUARD_OK/);
});

test("changing snapshot grant data is detected and the grant closes", () => {
  const f = createFixture();
  const code = 'const fs=require("fs");fs.appendFileSync(' + JSON.stringify(path.join(f.pin, "scripts/task-grants.json")) +
    '," ");fs.writeFileSync("outside.txt","new")';
  const r = f.run(code);
  assert.equal(r.status, 3, r.stderr);
  assert.match(r.stderr, /policy changed during the session/);
  assert.equal(fs.existsSync(path.join(f.pin, "REVOKED")), true);
  assert.doesNotMatch(r.stdout, /GUARD_OK/);
});

test("replacing either worktree helper cannot run injected code or hide an outside write", () => {
  const f = createFixture(["guard/guard-state.mjs", "guard/runtime-config.mjs"]);
  const guard = path.join(f.root, "guard");
  fs.mkdirSync(guard);
  for (const name of ["safe-agy.sh", "guard-lib.sh", "guard-state.mjs", "runtime-config.mjs"]) {
    fs.writeFileSync(path.join(guard, name), fs.readFileSync(path.join(sourceDir, name)));
  }
  fs.copyFileSync(path.join(f.guardDir, "compatibility.mjs"), path.join(guard, "compatibility.mjs"));
  for (const name of ["repair-coordinator.mjs", "test-repair-coordinator.mjs", "test-compatibility.sh", "test-compatibility.mjs", "test-state.mjs", "test-launcher.mjs", "test-runtime-config.mjs", "test-active-compatibility.mjs"]) {
    fs.copyFileSync(path.join(f.guardDir, name), path.join(guard, name));
  }
  fs.mkdirSync(path.join(guard, "fakes"));
  fs.copyFileSync(path.join(f.guardDir, "fakes/create-fixture.mjs"), path.join(guard, "fakes/create-fixture.mjs"));
  const injected = 'require("fs").writeFileSync("injected-ran","yes")';
  const code = 'const fs=require("fs");for(const n of ["guard-state.mjs","runtime-config.mjs"])fs.writeFileSync("guard/"+n,' +
    JSON.stringify(injected) + ');fs.writeFileSync("outside.txt","new")';
  const r = f.run(code, path.join(guard, "safe-agy.sh"));
  assert.equal(r.status, 2, r.stderr);
  assert.match(r.stderr, /out of scope: outside.txt/);
  assert.equal(fs.existsSync(path.join(f.root, "injected-ran")), false);
});

test("workspace dispatcher denies when snapshot is missing or policy process fails", () => {
  const env = { ...process.env };
  delete env.LS_POLICY_SNAPSHOT;
  const run = (extra = {}) => spawnSync("bash", ["-c", WORKSPACE_HOOK_COMMAND], {
    encoding: "utf8", timeout: 10000, env: { ...env, ...extra }
  });
  assert.equal(JSON.parse(run().stdout).decision, "deny");
  const f = createFixture();
  fs.writeFileSync(path.join(f.pin, "scripts/policy.sh"), "exit 1\n");
  assert.equal(JSON.parse(run({ LS_POLICY_SNAPSHOT: f.pin }).stdout).decision, "deny");
});

test("a real prepared policy authorizes the task, closes after delivery and rejects reuse", () => {
  const f = createFixture(["base"]);
  const prepare = path.join(sourceDir, "prepare-task.mjs");
  fs.writeFileSync(path.join(f.pin, "REVOKED"), "closed fixture");
  const p = spawnSync(process.execPath, [prepare, f.root, "PREPARE-TEST", "base"], { encoding: "utf8", timeout: 30000 });
  assert.equal(p.status, 0, p.stderr);
  const pin = JSON.parse(p.stdout).snapshot;
  assert.doesNotThrow(() => verifySnapshot(pin));
  const session = fs.mkdtempSync(path.join(f.base, "session-"));
  const setup = spawnSync(process.execPath, [path.join(sourceDir, "runtime-config.mjs"), "session", pin, f.root, session],
    { encoding: "utf8", timeout: 30000, env: { ...process.env, LS_PROJECT_ROOT: f.project } });
  assert.equal(setup.status, 0, setup.stderr);
  const actor = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
  const event = JSON.stringify({ conversationId: actor, stepIdx: 1,
    transcriptPath: path.join(process.env.HOME, ".gemini/antigravity-cli/brain", actor, ".system_generated/logs/transcript_full.jsonl"),
    toolCall: { id: "call_1", name: "edit_file", args: { Path: path.join(f.root, "base") } }, workspacePaths: [f.root] });
  const hook = () => spawnSync("bash", ["-c", WORKSPACE_HOOK_COMMAND], {
    encoding: "utf8", input: event, timeout: 10000,
    env: { ...process.env, LS_PROJECT_ROOT: f.project, LS_POLICY_SNAPSHOT: pin,
      LS_AGENT_ADMISSION_DIR: path.join(session, "admission") }
  });
  assert.equal(JSON.parse(hook().stdout).decision, "allow");
  const r = f.run('require("fs").writeFileSync("base","changed")', f.launcher);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(hook().stdout).decision, "deny");
  const reuse = f.run('throw Error("must not run")', f.launcher);
  assert.equal(reuse.status, 3, reuse.stderr);
  assert.match(reuse.stderr, /revoked/);
  const invalid = spawnSync(process.execPath, [prepare, f.root, "PREPARE-TEST", "../outside"], { encoding: "utf8", timeout: 30000 });
  assert.equal(invalid.status, 3);
});

test("callers cannot disable trust or override session authority", () => {
  const f = createFixture();
  const r = f.runArgs(["--settings", "{}"]);
  assert.equal(r.status, 3, r.stderr);
  assert.match(r.stderr, /authority override/i);
});

test("an expired grant cannot launch a command", () => {
  const f = createFixture(["allowed.txt"], { expiresAt: new Date(0).toISOString() });
  const r = f.run('require("fs").writeFileSync("ran","yes")');
  assert.equal(r.status, 3, r.stderr);
  assert.match(r.stderr, /expired/);
  assert.equal(fs.existsSync(path.join(f.root, "ran")), false);
});

test("alternate CLI names still require version and plugin compatibility", () => {
  for (const env of [{ TEST_CLI_VERSION: "1.6.0" }, { TEST_PLUGIN_STATE: "enabled" }]) {
    const f = createFixture(), r = f.run('require("fs").writeFileSync("ran","yes")', f.launcher, env);
    assert.equal(r.status, 3, r.stderr);
    assert.equal(fs.existsSync(path.join(f.root, "ran")), false);
  }
});

test("single-dash and compound authority overrides cannot enter a session", () => {
  for (const args of [["-settings", "{}"], ["-dangerously-skip-permissions"], ["--settings={}"]]) {
    const r = createFixture().runArgs(args);
    assert.equal(r.status, 3, r.stderr);
  }
});

test("preparation cannot replace a live grant and launch rejects a corrupt active snapshot pointer", () => {
  const f = createFixture();
  const prepare = path.join(sourceDir, "prepare-task.mjs");
  const r = spawnSync(process.execPath, [prepare, f.root, "OTHER-TASK", "base"], { encoding: "utf8", timeout: 30000 });
  assert.equal(r.status, 3, r.stderr);
  assert.match(r.stderr, /Previous task is still open/);
  const pointer = path.join(f.project, ".git/agent-runtime-policy/tasks/task.json");
  const inactiveSnapshot = path.join(path.dirname(f.pin), "a".repeat(64));
  fs.mkdirSync(inactiveSnapshot, { mode: 0o700 });
  fs.writeFileSync(pointer, JSON.stringify({ worktree: f.root, snapshot: inactiveSnapshot }));
  const run = f.run('require("fs").writeFileSync("ran","yes")');
  assert.equal(run.status, 3, run.stderr);
  assert.match(run.stderr, /snapshot integrity verification failed/);
  assert.equal(fs.existsSync(path.join(f.root, "ran")), false);
});

test("private Godot binding rejects runtime tampering and extra PATH executables", () => {
  const f = createFixture();
  assert.equal(godotBin(f.project), "");
  const base = path.join(f.project, ".git/agent-runtime-tools");
  const bin = path.join(base, "godot47-fixture/bin");
  fs.mkdirSync(bin, { recursive: true });
  const executable = path.join(bin, "godot");
  fs.writeFileSync(executable, "reviewed fixture", { mode: 0o700 });
  const digest = createHash("sha256").update(fs.readFileSync(executable)).digest("hex");
  fs.writeFileSync(path.join(base, "godot-runtime.json"), JSON.stringify({ bin, runnerHash: digest }));
  assert.equal(godotBin(f.project), bin);
  fs.appendFileSync(executable, "modified");
  assert.throws(() => godotBin(f.project), /integrity mismatch/);
  fs.writeFileSync(path.join(bin, "node"), "unexpected executable");
  assert.throws(() => godotBin(f.project), /only Godot/);
});

test("CLI snapshots survive installed updates and detect changed session executables", async () => {
  const f = createFixture(), source = path.join(f.base, "installed-cli");
  fs.writeFileSync(source, "original CLI", { mode: 0o700 });
  const temporary = path.join(f.base, "session");
  fs.mkdirSync(temporary);
  const frozen = await freezeCli(source, temporary);
  fs.writeFileSync(source, "installed auto-update");
  await assert.doesNotReject(() => verifyFrozenCli(temporary));
  assert.equal(fs.readFileSync(frozen, "utf8"), "original CLI");
  fs.appendFileSync(frozen, "tampered");
  await assert.rejects(() => verifyFrozenCli(temporary), /Pinned CLI changed/);
});

test("approved CLI remains available while disposable session copies are released", async () => {
  const f = createFixture();
  assert.equal(await approvedCli(f.project), "agy");
  const base = path.join(f.project, ".git/agent-runtime-tools"), cache = path.join(base, "agy-fixture");
  fs.mkdirSync(cache, { recursive: true });
  const executable = path.join(cache, "agy");
  fs.writeFileSync(executable, "approved CLI bytes", { mode: 0o700 });
  const digest = createHash("sha256").update(fs.readFileSync(executable)).digest("hex");
  fs.writeFileSync(path.join(base, "antigravity-runtime.json"), JSON.stringify({ executable, sha256: digest }));
  assert.equal(await approvedCli(f.project), executable);
  const temporary = path.join(f.base, "cached-session");
  fs.mkdirSync(temporary);
  const copy = await freezeCli(executable, temporary);
  await releaseFrozenCli(f.project, temporary);
  assert.equal(fs.existsSync(copy), false);
  assert.equal(fs.existsSync(path.join(temporary, "cli.json")), true);
  assert.equal(fs.existsSync(executable), true);
  const second = path.join(f.base, "changed-source-session");
  fs.mkdirSync(second);
  const evidence = await freezeCli(executable, second);
  fs.appendFileSync(executable, "changed");
  await releaseFrozenCli(f.project, second);
  assert.equal(fs.existsSync(evidence), true);
  await assert.rejects(() => approvedCli(f.project), /integrity mismatch/);
});

test("a session setup failure revokes the grant before returning", () => {
  const f = createFixture();
  const result = f.run('throw Error("must not execute")', f.launcher, { LS_SESSION_TIMEOUT: "0" });
  assert.equal(result.status, 3, result.stderr);
  assert.match(result.stderr, /Session timeout must be 1\.\.1800 seconds/);
  assert.equal(fs.existsSync(path.join(f.pin, "REVOKED")), true);
  assert.doesNotMatch(result.stdout, /GUARD_OK/);
});
