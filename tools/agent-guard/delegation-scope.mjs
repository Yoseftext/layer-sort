#!/usr/bin/env node
// Validate a proposed native delegation against the current operator-prepared
// grant. This is a planning check, not an authority issuer or actor sandbox.
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { taskGrant } from './runtime-config.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const DENIED = reason => ({status:'DENIED', reason, child_grant_created:false});
const keys = ['agent','files','phone','seconds','taskId'];

export function assessDelegation(parent, request, now = Date.now()) {
  if (!parent || typeof parent !== 'object' || !Array.isArray(parent.files) ||
      !Number.isFinite(now) || !Number.isFinite(Date.parse(parent.expiresAt)) || Date.parse(parent.expiresAt) <= now)
    return DENIED('Parent grant is missing or expired');
  if (!request || typeof request !== 'object' || Array.isArray(request) ||
      Object.keys(request).sort().join(',') !== keys.join(',') ||
      typeof request.taskId !== 'string' || !/^[A-Z0-9][A-Z0-9-]{2,63}$/.test(request.taskId) ||
      request.taskId === parent.taskId ||
      typeof request.agent !== 'string' || !/^[a-z][a-z0-9-]{1,63}$/.test(request.agent) ||
      !Number.isSafeInteger(request.seconds) || request.seconds < 5 || request.seconds > 1800 ||
      typeof request.phone !== 'boolean' || !Array.isArray(request.files) || request.files.length > 48 ||
      request.files.some(f => typeof f !== 'string' || f.length === 0 || f.length > 240) ||
      new Set(request.files).size !== request.files.length)
    return DENIED('Invalid delegated task request');
  if (request.files.some(f => !parent.files.includes(f))) return DENIED('Requested file exceeds parent grant');
  const cap = parent.devicePlay;
  if (request.phone && (!cap || !/^[1-9][0-9]{0,19}$/.test(cap.runId || '') ||
      !/^[0-9a-f]{40}$/.test(cap.commit || '') || !/^[0-9a-f]{64}$/.test(cap.apkSha256 || '')))
    return DENIED('Parent grant does not include a valid play session');
  if (now + request.seconds * 1000 > Date.parse(parent.expiresAt))
    return DENIED('Requested time exceeds parent grant');
  return {status:'WITHIN_PARENT', parent_task:parent.taskId, task_id:request.taskId,
          agent:request.agent, requested_files:request.files, requested_phone:request.phone,
          requested_seconds:request.seconds, enforced_scope:'PARENT_ONLY',
          child_grant_created:false, child_expiry_enforced:false,
          note:'Planning result only; native subagents inherit the parent grant and may have its full scope.'};
}

async function main(args) {
  const [taskId, agent, secondsText, mode, ...files] = args;
  if (args.length < 4 || !/^[1-9][0-9]{0,3}$/.test(secondsText || '') || !['read','play'].includes(mode))
    throw Error('Usage: delegation-check TASK-ID AGENT SECONDS read|play [PARENT-FILES...]');
  const pin = process.env.LS_POLICY_SNAPSHOT;
  if (!pin) throw Error('No active parent task grant');
  const parent = await taskGrant(pin, ROOT);
  return assessDelegation(parent, {taskId, agent, seconds:Number(secondsText), phone:mode === 'play', files});
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  try {
    const result = await main(process.argv.slice(2));
    console.log(JSON.stringify(result));
    process.exitCode = result.status === 'WITHIN_PARENT' ? 0 : 2;
  } catch (error) {
    console.log(JSON.stringify(DENIED(error.message)));
    process.exitCode = 2;
  }
}
