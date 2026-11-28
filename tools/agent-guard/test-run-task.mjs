import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const source = path.dirname(fileURLToPath(import.meta.url));
function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ls-task-runner-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  fs.copyFileSync(path.join(source, "run-task.mjs"), path.join(dir, "run-task.mjs"));
  fs.writeFileSync(path.join(dir, "runtime-config.mjs"),
    'import fs from "node:fs"; export async function taskGrant() {} export function revoke(pin) {fs.writeFileSync(pin + ".revoked", "yes");}');
  fs.writeFileSync(path.join(dir, "prepare-task.mjs"),
    'const [worktree,taskId]=process.argv.slice(2); if(taskId==="BAD") process.exit(2); console.log(JSON.stringify({worktree,taskId,snapshot:process.env.FIXTURE_PIN}));');
  fs.writeFileSync(path.join(dir, "safe-agy.sh"), '#!/bin/bash\nprintf "%s\\n" "$@" > "$FIXTURE_ARGS"\nexit "${FIXTURE_STATUS:-0}"\n');
  const env = { ...process.env, FIXTURE_PIN: path.join(dir,"grant"), FIXTURE_ARGS: path.join(dir,"args") };
  return {dir, env};
}

test("runner passes task to launcher and revokes grant", (t) => {
  const f = fixture(t);
  const result = spawnSync(process.execPath, [path.join(f.dir,"run-task.mjs"), f.dir, "TASK", "--", "--agent", "lead"],
    {env:f.env, encoding:"utf8"});
  assert.equal(result.status, 0, result.stderr);
  assert.equal(fs.readFileSync(f.env.FIXTURE_ARGS,"utf8"), f.dir + "\n--\n--agent\nlead\n");
  assert.equal(fs.readFileSync(f.env.FIXTURE_PIN + ".revoked","utf8"), "yes");
});

test("runner revokes grant if launcher fails", (t) => {
  const f = fixture(t);
  const result = spawnSync(process.execPath, [path.join(f.dir,"run-task.mjs"), f.dir, "TASK", "--", "--agent", "lead"],
    {env:{...f.env,FIXTURE_STATUS:"42"},encoding:"utf8"});
  assert.equal(result.status, 42, result.stderr);
  assert.equal(fs.readFileSync(f.env.FIXTURE_PIN + ".revoked","utf8"), "yes");
});

test("runner does not launch if task preparation fails", (t) => {
  const f = fixture(t);
  const result = spawnSync(process.execPath, [path.join(f.dir,"run-task.mjs"), f.dir, "BAD", "--", "--agent", "lead"],
    {env:f.env,encoding:"utf8"});
  assert.equal(result.status, 3);
  assert.equal(fs.existsSync(f.env.FIXTURE_ARGS), false);
});
