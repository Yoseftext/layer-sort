import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { evaluate } from '../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs';
const root=process.cwd();
const registry={ [path.basename(root)]: {taskId:'PARENT-TASK',files:['README.md'],expiresAt:new Date(Date.now()+600000).toISOString()} };
const ev = command => ({toolCall:{name:'run_command',args:{CommandLine:command,Cwd:root}},workspacePaths:[root]});
const base='tools/device-tests/agentctl learn';
test('learning accepts bounded records only under active task',()=>{
  for(const suffix of [' recent',' evidence TASK-ONE',' recent agents',' recent game',' recent device',' recent tooling',' record TASK-ONE agents PASS logs/run.json checked'])
    assert.equal(evaluate(ev(base+suffix),registry).decision,'allow');
  assert.equal(evaluate(ev(base+' recent'),{}).decision,'deny');
});
test('learning denies path traversal, invalid status and shell commands',()=>{
  for(const suffix of [' evidence ../outside',' evidence TASK-ONE extra',' recent unknown',' recent agents extra',' recent ../game',' record TASK-ONE agents PASS ../outside checked',' record TASK-ONE agents MAYBE logs/run.json checked',' recent;id',' record TASK-ONE agents PASS /etc/passwd checked'])
    assert.equal(evaluate(ev(base+suffix),registry).decision,'deny',suffix);
});
