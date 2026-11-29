import { test } from 'node:test';
import assert from 'node:assert/strict';
import { assessDelegation } from './delegation-scope.mjs';

const now = Date.parse('2026-11-29T00:00:00.000Z');
const parent = {taskId:'TASK-PARENT', files:['scripts/domain/game.gd','tests/example.gd'], expiresAt:new Date(now+600000).toISOString()};
const child = {taskId:'TASK-CHILD', agent:'implementer', seconds:120, phone:false, files:['scripts/domain/game.gd']};

test('bounded subtask stays within parent and clearly reports shared enforcement', () => {
  const result=assessDelegation(parent,child,now);
  assert.equal(result.status,'WITHIN_PARENT');
  assert.equal(result.enforced_scope,'PARENT_ONLY');
  assert.equal(result.child_grant_created,false);
  assert.equal(result.child_expiry_enforced,false);
});

test('reject file expansion, extra phone authority and expired or overlong delegation', () => {
  assert.equal(assessDelegation(parent,{...child,files:['outside.gd']},now).status,'DENIED');
  assert.equal(assessDelegation(parent,{...child,phone:true},now).status,'DENIED');
  assert.equal(assessDelegation(parent,{...child,seconds:601},now).status,'DENIED');
  assert.equal(assessDelegation({...parent,expiresAt:new Date(now-1).toISOString()},child,now).status,'DENIED');
});

test('phone task is not expanded beyond an existing parent phone scope', () => {
  const withPhone={...parent,devicePlay:{runId:'1',commit:'a'.repeat(40),apkSha256:'b'.repeat(64)}};
  const result=assessDelegation(withPhone,{...child,phone:true,files:[]},now);
  assert.equal(result.status,'WITHIN_PARENT');
  assert.equal(result.child_grant_created,false);
});

test('reject malformed input, duplicate paths, unsafe task identities and extra fields', () => {
  for (const req of [{...child,files:['scripts/domain/game.gd','scripts/domain/game.gd']},
    {...child,taskId:'../escape'}, {...child,agent:'Agent Name'}, {...child,seconds:true},
    {...child,files:['../bad']}, {...child,extra:true}]) assert.equal(assessDelegation(parent,req,now).status,'DENIED');
});

test('command without a prepared parent grant is denied', async () => {
  const { spawnSync } = await import('node:child_process');
  const env = {...process.env};
  delete env.LS_POLICY_SNAPSHOT;
  const result = spawnSync('node', ['tools/agent-guard/delegation-scope.mjs','CHILD-TASK','implementer','60','read','README.md'], {env,encoding:'utf8'});
  assert.equal(result.status,2);
  assert.equal(JSON.parse(result.stdout).status,'DENIED');
});
