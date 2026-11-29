import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { evaluate } from '../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs';
const root=process.cwd();
const registry={ [path.basename(root)]: {taskId:'PARENT-TASK',files:['README.md'],expiresAt:new Date(Date.now()+600000).toISOString()} };
const ev = command => ({toolCall:{name:'run_command',args:{CommandLine:command,Cwd:root}},workspacePaths:[root]});
const ok='tools/device-tests/agentctl schedule active main P1 no 30 pending research P3 no 20';
test('a live task can request bounded scheduling advice',()=>assert.equal(evaluate(ev(ok),registry).decision,'allow'));
test('scheduler is blocked without a live grant or with shell or option injection',()=>{
  assert.equal(evaluate(ev(ok),{}).decision,'deny');
  for(const command of [ok+';id',ok+' --request',ok+' '+('x '.repeat(70)).trim()]) assert.equal(evaluate(ev(command),registry).decision,'deny',command);
});
test('an active task may save and inspect a bounded checkpoint without granting replay',()=>{
  const base='tools/device-tests/agentctl checkpoint';
  for (const suffix of [' automatic status',' inspect check-1',' save check-1 active main P1 no 30 pending research P3 no 20'])
    assert.equal(evaluate(ev(base+suffix),registry).decision,'allow');
  for (const suffix of [' automatic anything',' automatic status extra',' inspect ../escape',' save ../escape active main P1 no 30',' save check-1 --request x',' inspect check-1 extra',' save check-1 active main P1 no 30;id'])
    assert.equal(evaluate(ev(base+suffix),registry).decision,'deny');
  assert.equal(evaluate(ev(base+' inspect check-1'),{}).decision,'deny');
  assert.equal(evaluate(ev(base+' automatic status'),{}).decision,'deny');
});
