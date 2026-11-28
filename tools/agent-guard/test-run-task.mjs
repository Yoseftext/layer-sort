import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn, spawnSync } from "node:child_process";
import { setTimeout as delay } from "node:timers/promises";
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


for (const [signal, expected] of [["SIGTERM", 143], ["SIGINT", 130]]) {
  test(`interrupt ${signal} stops launcher descendants and revokes grant`, async (t) => {
    const f = fixture(t);
    const shell = fs.readFileSync(path.join(source, "safe-agy.sh"), "utf8");
    const start = shell.indexOf("  # timeout creates its own process group.");
    const end = shell.indexOf("  node \"$RUNTIME_HELPER\" verify-cli", start);
    assert.ok(start > 0 && end > start);
    const body = shell.slice(start, end);
    const helper = path.join(f.dir, "fake-child.mjs");
    fs.writeFileSync(helper, `import fs from "node:fs"; import {spawn} from "node:child_process";
const child=spawn("sleep",["30"],{stdio:"ignore"});
fs.writeFileSync(process.env.FIXTURE_CHILD, String(child.pid));
setInterval(()=>{},1000);`);
    fs.writeFileSync(path.join(f.dir, "safe-agy.sh"), `#!/bin/bash
W="$FIXTURE_W"; COMPAT_HELPER="$FIXTURE_HELPER"; TMP="$FIXTURE_W"; BUDGET=30
trap 'echo done > "$FIXTURE_CLEANUP"' EXIT
${body}
exit "$RC"
`);
    const env = {...f.env, FIXTURE_W:f.dir, FIXTURE_HELPER:helper,
      FIXTURE_CHILD:path.join(f.dir,"child.pid"), FIXTURE_CLEANUP:path.join(f.dir,"cleanup")};
    const runner = spawn(process.execPath, [path.join(f.dir,"run-task.mjs"), f.dir, "TASK", "--", "--agent", "lead"], {env,stdio:"ignore"});
    t.after(() => { try { runner.kill("SIGKILL"); } catch {} });
    for (let i=0; i<120 && !fs.existsSync(env.FIXTURE_CHILD); i++) await delay(50);
    assert.ok(fs.existsSync(env.FIXTURE_CHILD), "descendant did not start");
    const pid = Number(fs.readFileSync(env.FIXTURE_CHILD,"utf8"));
    const exited = new Promise(resolve => runner.once("exit", (code, sig) => resolve({code,sig})));
    runner.kill(signal);
    const result = await Promise.race([exited,delay(5000).then(()=>{throw Error("runner did not stop");})]);
    assert.equal(result.code, expected);
    assert.equal(fs.readFileSync(f.env.FIXTURE_PIN+".revoked","utf8"), "yes");
    assert.equal(fs.readFileSync(env.FIXTURE_CLEANUP,"utf8").trim(), "done");
    let running = true;
    for (let i=0; i<40; i++) {
      try { const stat=fs.readFileSync(`/proc/${pid}/stat`,"utf8"); if (/\) Z /.test(stat)) {running=false; break;} }
      catch(e) { if(e.code==="ENOENT") {running=false; break;} throw e; }
      await delay(50);
    }
    assert.equal(running, false, "descendant remained running");
  });
}
