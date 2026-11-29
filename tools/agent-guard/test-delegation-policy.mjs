import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import { evaluate } from '../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs';

const root=process.cwd();
const registry={ [path.basename(root)]: {taskId:'PARENT-TASK',files:['README.md'],expiresAt:new Date(Date.now()+600000).toISOString()} };
const ev = command => ({toolCall:{name:'run_command',args:{CommandLine:command,Cwd:root}},workspacePaths:[root]});
const ok='tools/device-tests/agentctl delegation-check CHILD-TASK implementer 60 read README.md';
test('a live worktree grant permits a narrow delegation check',()=>assert.equal(evaluate(ev(ok),registry).decision,'allow'));
test('no grant, excessive scope, invalid time or raw shell are denied',()=>{
  assert.equal(evaluate(ev(ok),{}).decision,'deny');
  for(const command of [ok.replace('README.md','other.txt'),ok.replace(' 60 ',' 0 '),ok.replace(' read ',' play '),ok+';id',ok+' --anything'])
    assert.equal(evaluate(ev(command),registry).decision,'deny',command);
});
