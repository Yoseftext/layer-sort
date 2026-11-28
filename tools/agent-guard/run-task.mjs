#!/usr/bin/env node
// Thin operator convenience around the existing task grant and safe launcher.
// It does not grant the agent authority to issue or widen its own grant.
import { spawn, spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { revoke, taskGrant } from "./runtime-config.mjs";

const dir = path.dirname(fileURLToPath(import.meta.url));

function usage() {
  return "Usage: node tools/agent-guard/run-task.mjs WORKTREE TASK-ID [FILES... | --play-session RUN COMMIT SHA | --capture-restore RUN COMMIT SHA] -- AGY-ARGS...";
}

async function main(args) {
  const separator = args.indexOf("--");
  if (separator < 2 || separator === args.length - 1) throw Error(usage());
  const [worktree, taskId, ...scope] = args.slice(0, separator);
  const prepared = spawnSync(process.execPath, [path.join(dir, "prepare-task.mjs"),
    worktree, taskId, ...scope], { encoding: "utf8", timeout: 30000, maxBuffer: 1024 * 1024 });
  if (prepared.error || prepared.status !== 0) {
    throw Error("Task preparation failed: " + (prepared.stderr || prepared.error?.message || "unknown"));
  }
  let record;
  try { record = JSON.parse(prepared.stdout); }
  catch { throw Error("Preparation returned invalid output; inspect active task before retrying."); }
  const pin = record.snapshot;
  if (!pin || record.taskId !== taskId || record.worktree !== path.resolve(worktree)) {
    throw Error("Preparation returned mismatched task data; inspect active task before retrying.");
  }
  let code = 3;
  let pendingSignal = null;
  let child;
  const forward = (signal) => {
    pendingSignal = signal;
    if (child?.pid) {
      try { process.kill(-child.pid, signal); }
      catch (error) { if (error.code !== "ESRCH") throw error; }
    }
  };
  process.on("SIGINT", forward);
  process.on("SIGTERM", forward);
  try {
    await taskGrant(pin, path.resolve(worktree));
    child = spawn("/usr/bin/bash", [path.join(dir, "safe-agy.sh"),
      path.resolve(worktree), "--", ...args.slice(separator + 1)], { stdio: "inherit", detached: true });
    if (pendingSignal) forward(pendingSignal);
    code = await new Promise((resolve) => {
      child.once("error", () => resolve(3));
      child.once("exit", (status, signal) => resolve(status ?? (signal === "SIGINT" ? 130 : 143)));
    });
  } finally {
    process.removeListener("SIGINT", forward);
    process.removeListener("SIGTERM", forward);
    try { revoke(pin); }
    catch (error) { console.error("TASK_CLEANUP_UNKNOWN: " + error.message); code = 3; }
  }
  return code;
}

main(process.argv.slice(2)).then((code) => { process.exitCode = code; })
  .catch((error) => { console.error("TASK_RUNNER_FAIL: " + error.message); process.exitCode = 3; });
