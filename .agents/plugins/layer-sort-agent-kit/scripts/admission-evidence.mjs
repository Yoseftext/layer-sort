// Pure parser for a narrow, observed Antigravity transcript shape.
// Records must already be parsed. This module neither reads paths nor changes
// admission state; it does not establish transcript provenance or freshness.

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const STAMP = "(?:Created At: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\\.[0-9]+)?(?:Z|[+-][0-9]{2}:[0-9]{2})\\nCompleted At: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\\.[0-9]+)?(?:Z|[+-][0-9]{2}:[0-9]{2})\\n){1,2}";
const INVOCATION = new RegExp("^" + STAMP + "Created the following subagent:\\n(\\{[\\s\\S]*\\})\\nThe subagent will send you a message when it has completed its task or requires guidance\\. There is no need to poll for its response\\.$");
const KILL = new RegExp("^" + STAMP + "Successfully killed ([1-9][0-9]*) subagent\\(s\\) and their descendants\\.\\nKilled roles: ([^\\r\\n]+)$");
const object = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const isUuid = (value) => typeof value === "string" && UUID.test(value);
const hasOnlyKeys = (value, keys) => object(value) && Object.keys(value).sort().join(",") === [...keys].sort().join(",");

function pair(records, stepIndex, name) {
  if (!Array.isArray(records) || !Number.isSafeInteger(stepIndex) || stepIndex < 1 ||
      records.some((r) => !object(r) || !Number.isSafeInteger(r.step_index) || r.step_index < 0)) return null;
  const results = records.filter((r) => r.step_index === stepIndex);
  const planners = records.filter((r) => r.step_index === stepIndex - 1);
  if (results.length !== 1 || planners.length !== 1) return null;
  const result = results[0], planner = planners[0];
  const pos = records.indexOf(result);
  if (pos < 1 || records[pos - 1] !== planner ||
      planner.source !== "MODEL" || planner.type !== "PLANNER_RESPONSE" || planner.status !== "DONE" ||
      result.source !== "MODEL" || result.type !== "GENERIC" || result.status !== "DONE" ||
      Object.hasOwn(planner, "error") || Object.hasOwn(result, "error") ||
      !Array.isArray(planner.tool_calls) || planner.tool_calls.length !== 1 ||
      !object(planner.tool_calls[0]) || planner.tool_calls[0].name !== name ||
      !object(planner.tool_calls[0].args) || typeof result.content !== "string") return null;
  return { args: planner.tool_calls[0].args, content: result.content };
}

function fileUri(value) {
  if (typeof value !== "string") return null;
  try {
    const uri = new URL(value);
    if (uri.protocol !== "file:" || uri.host || uri.search || uri.hash ||
        !uri.pathname.startsWith("/") || /%2f|%5c/i.test(uri.pathname)) return null;
    return uri;
  } catch { return null; }
}

export function resolveInvocationInfo(records, stepIndex) {
  const matched = pair(records, stepIndex, "invoke_subagent");
  if (!matched) return null;
  const { args, content } = matched;
  if (!["Prompt", "Role", "TypeName"].every((key) => typeof args[key] === "string" && args[key].length > 0)) return null;
  const match = INVOCATION.exec(content);
  if (!match) return null;
  const json = match[1];
  // Escapes could hide a duplicate property name. Reject them rather than
  // attempting to reproduce the runtime's JSON string decoding semantics.
  if (json.includes("\\")) return null;
  // JSON.parse accepts duplicate members. Reject them before interpreting
  // evidence so no alternate parser can see a different identity.
  for (const key of ["conversationId", "logAbsoluteUri", "workspaceUris"]) {
    if ((json.match(new RegExp('"' + key + '"\\s*:', "g")) || []).length !== 1) return null;
  }
  let details;
  try { details = JSON.parse(json); } catch { return null; }
  if (!hasOnlyKeys(details, ["conversationId", "logAbsoluteUri", "workspaceUris"]) ||
      !isUuid(details.conversationId) || !Array.isArray(details.workspaceUris) ||
      details.workspaceUris.length === 0 || !details.workspaceUris.every(fileUri)) return null;
  const log = fileUri(details.logAbsoluteUri);
  if (!log || !log.pathname.endsWith("/" + details.conversationId + "/.system_generated/logs/transcript.jsonl")) return null;
  return { conversationId: details.conversationId, typeName: args.TypeName };
}

export function resolveInvocation(records, stepIndex) {
  return resolveInvocationInfo(records, stepIndex)?.conversationId ?? null;
}

export function verifyKill(records, stepIndex, targetIds) {
  if (!Array.isArray(targetIds) || targetIds.length === 0 ||
      !targetIds.every(isUuid) || new Set(targetIds).size !== targetIds.length) return false;
  const matched = pair(records, stepIndex, "manage_subagents");
  if (!matched || !hasOnlyKeys(matched.args, ["Action", "ConversationIds"]) ||
      matched.args.Action !== "kill" || !Array.isArray(matched.args.ConversationIds) ||
      matched.args.ConversationIds.length !== targetIds.length ||
      !matched.args.ConversationIds.every(isUuid) ||
      new Set(matched.args.ConversationIds).size !== targetIds.length ||
      !matched.args.ConversationIds.every((id) => targetIds.includes(id))) return false;
  const match = KILL.exec(matched.content);
  if (!match || Number(match[1]) !== targetIds.length ||
      /\b(?:error|failed|failure|denied|unable)\b/i.test(match[2])) return false;
  return true;
}
