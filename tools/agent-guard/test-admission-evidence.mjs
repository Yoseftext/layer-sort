import { test } from "node:test";
import assert from "node:assert/strict";
import { resolveInvocation, verifyKill } from "../../.agents/plugins/layer-sort-agent-kit/scripts/admission-evidence.mjs";

const child = "3fbca6f7-3128-4c5e-9dde-b9da62ff5318";
const other = "2ddefaf0-4321-4321-8321-123456789012";
const stamp = "Created At: 2026-11-29T15:09:29+02:00\nCompleted At: 2026-11-29T15:09:29+02:00\n".repeat(2);
const planner = (step, name, args) => ({ step_index: step, source: "MODEL", type: "PLANNER_RESPONSE", status: "DONE", tool_calls: [{ name, args }] });
const result = (step, content) => ({ step_index: step, source: "MODEL", type: "GENERIC", status: "DONE", content });
const invocation = (id = child) => [
  planner(2, "invoke_subagent", { Prompt: "Read the file.", Role: "Reader", TypeName: "trace-worker" }),
  result(3, stamp + "Created the following subagent:\n" +
    JSON.stringify({ conversationId: id, logAbsoluteUri: `file:///root/.gemini/antigravity-cli/brain/${id}/.system_generated/logs/transcript.jsonl`, workspaceUris: ["file:///tmp/probe"] }, null, 2) +
    "\nThe subagent will send you a message when it has completed its task or requires guidance. There is no need to poll for its response.")
];
const killing = (ids = [child], count = ids.length) => [
  planner(6, "manage_subagents", { Action: "kill", ConversationIds: ids }),
  result(7, stamp + `Successfully killed ${count} subagent(s) and their descendants.\nKilled roles: Trace Worker Reader`)
];
const clone = (x) => structuredClone(x);

test("resolves the sanitized native invocation result and accepts unrelated steps", () => {
  assert.equal(resolveInvocation([{step_index: 1, type:"SYSTEM_MESSAGE"}, ...invocation()], 3), child);
});

test("verifies the sanitized native kill result and an exact multi-target set", () => {
  assert.equal(verifyKill(killing(), 7, [child]), true);
  assert.equal(verifyKill(killing([child, other]), 7, [other, child]), true);
});

test("rejects incomplete, duplicate, non-adjacent, and wrong step records", () => {
  const a = invocation();
  for (const records of [[], [a[0]], [a[1]], [...a, clone(a[1])], [a[1], a[0]], [a[0], {step_index: 99}, a[1]]]) {
    assert.equal(resolveInvocation(records, 3), null);
  }
  const b = killing();
  for (const records of [[], [b[0]], [b[1]], [...b, clone(b[0])], [b[1], b[0]], [b[0], {step_index: 99}, b[1]]]) {
    assert.equal(verifyKill(records, 7, [child]), false);
  }
});

test("rejects wrong record type, source, status, and multiple calls", () => {
  for (const operation of ["invocation", "kill"]) {
    const base = operation === "invocation" ? invocation() : killing();
    for (const [index, field, value] of [[0,"type","GENERIC"],[1,"type","PLANNER_RESPONSE"],[0,"status","ERROR"],[1,"status","ERROR"],[0,"source","USER"],[1,"source","USER"],[0,"tool_calls",[{name:"invoke_subagent",args:{}},{name:"other",args:{}}]]]) {
      const records = clone(base); records[index][field] = value;
      if (operation === "invocation") assert.equal(resolveInvocation(records, 3), null);
      else assert.equal(verifyKill(records, 7, [child]), false);
    }
  }
});

test("rejects malformed or spoofed invocation responses and identifiers", () => {
  for (const replacement of [
    "Created the following subagent: " + child,
    stamp + "Created the following subagent:\n" + JSON.stringify({conversationId:child}) + "\nError: failed",
    invocation()[1].content + "\nError: spawn failed",
    invocation()[1].content.replace(child, child.toUpperCase()),
    invocation()[1].content.replace(`"conversationId": "${child}"`, `"conversationId": "${other}", "conversation\\u0049d": "${child}"`),
    invocation()[1].content.replace(`"conversationId": "${child}"`, `"conversationId": "${child}", "conversationId": "${other}"`),
    invocation()[1].content.replace("Created the following subagent:", "Created two subagents:"),
  ]) {
    const records = invocation(); records[1].content = replacement;
    assert.equal(resolveInvocation(records, 3), null);
  }
  for (const id of ["x", child.toUpperCase(), "", child + "x"]) assert.equal(resolveInvocation(invocation(id), 3), null);
  const wrong = invocation(); wrong[0].tool_calls[0].name = "other";
  assert.equal(resolveInvocation(wrong, 3), null);
});

test("rejects kill_all, text-only, mismatched count or target, and contradictory output", () => {
  const variants = [
    () => { const x=killing(); x[0].tool_calls[0].args.Action="kill_all"; return x; },
    () => { const x=killing(); x[0].tool_calls[0].name="invoke_subagent"; return x; },
    () => { const x=killing(); x[0].tool_calls[0].args.ConversationIds=[other]; return x; },
    () => killing([child], 2),
    () => { const x=killing(); x[1].content += "\nError: still running"; return x; },
    () => { const x=killing(); x[1].content = "Successfully killed 1 subagent(s) and their descendants."; return x; },
    () => { const x=killing(); x[1].content += "\nSuccessfully killed 1 subagent(s) and their descendants."; return x; },
    () => { const x=killing(); x[0].tool_calls[0].args.extra = true; return x; },
  ];
  for (const make of variants) assert.equal(verifyKill(make(), 7, [child]), false);
  for (const ids of [[], [child,child], [child.toUpperCase()], ["bad"], null]) {
    assert.equal(verifyKill(killing(), 7, ids), false);
  }
});

test("rejects failure words inside the native killed roles line", () => {
  for (const word of ["error", "failed", "failure", "denied", "unable"]) {
    const records = killing();
    records[1].content = records[1].content.replace("Trace Worker Reader", `Trace ${word.toUpperCase()} Reader`);
    assert.equal(verifyKill(records, 7, [child]), false, word);
  }
});

test("fails closed on malformed input and invalid step indices", () => {
  for (const records of [null, {}, "text", [null], [1]]) {
    assert.equal(resolveInvocation(records, 3), null);
    assert.equal(verifyKill(records, 7, [child]), false);
  }
  for (const index of [-1, 0, 3.1, "3", NaN]) assert.equal(resolveInvocation(invocation(), index), null);
  for (const index of [-1, 0, 7.1, "7", NaN]) assert.equal(verifyKill(killing(), index, [child]), false);
});

test('multi-tool kill without native correlation stays unverified even when first result looks successful', () => {
  const r = killing();
  r[0].tool_calls.push({name:'read_file',args:{Path:'/tmp/file'}},
    {name:'run_command',args:{CommandLine:'git status --short'}},
    {name:'run_command',args:{CommandLine:'git diff file'}});
  r.push(result(8,'file contents'),result(9,'clean'),{...result(10,'denied'),status:'ERROR'});
  assert.equal(verifyKill(r,7,[child]),false);
  // An unrelated file read could contain the exact kill text. Content is not a correlation ID.
  const swapped = clone(r); swapped[1].content='file contents'; swapped[2].content=killing()[1].content;
  assert.equal(verifyKill(swapped,8,[child]),false);
  assert.equal(verifyKill(killing(),7,[child]),true);
});
