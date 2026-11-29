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
