import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { admissionControl } from '../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs';

function fixture(capacity=3) {
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'ls-admission-')); fs.chmodSync(dir,0o700);
  const snapshot=path.join(dir,'snapshot'); fs.mkdirSync(snapshot,{mode:0o700});
  const grant={taskId:'TEST-TASK',sessionId:'test-session',expiresAt:new Date(Date.now()+60000).toISOString()};
  fs.writeFileSync(path.join(dir,'state.json'),JSON.stringify({snapshot,sessionId:grant.sessionId,expiresAt:grant.expiresAt,capacity,used:0}),{mode:0o600});
  return {dir,snapshot,grant};
}
const act=(f, action, value)=>admissionControl(f.dir,f.snapshot,f.grant,action,value,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
test('capacity includes lead and never reuses an unverified child slot',()=>{
 const f=fixture(2); assert.equal(act(f,'admit').decision,'allow');
 assert.equal(act(f,'admit').decision,'deny'); assert.equal(act(f,'status').used,1);
 assert.equal(act(f,'set',1).decision,'deny'); assert.equal(act(f,'set',3).decision,'allow');
 assert.equal(act(f,'admit').decision,'allow'); assert.equal(act(f,'admit').decision,'deny');
});
test('expired, revoked, malformed or wrong-session state denies',()=>{
 for(const type of ['revoked','expired','wrong','malformed']) {
  const f=fixture(); if(type==='revoked')fs.writeFileSync(path.join(f.snapshot,'REVOKED'),'x');
  if(type==='expired')f.grant.expiresAt=new Date(Date.now()-1000).toISOString();
  if(type==='wrong')f.grant.sessionId='different';
  if(type==='malformed')fs.writeFileSync(path.join(f.dir,'state.json'),'not json');
  assert.equal(act(f,'admit').decision,'deny',type);
 }
});
test('simultaneous admissions cannot consume more than available slots',async()=>{
 const f=fixture(3), moduleUrl=new URL('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs',import.meta.url).href;
 const script=`import { admissionControl } from ${JSON.stringify(moduleUrl)}; const f=${JSON.stringify(f)}; console.log(JSON.stringify(admissionControl(f.dir,f.snapshot,f.grant,'admit',undefined,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')))`;
 const jobs=Array.from({length:8},()=>new Promise((resolve,reject)=>{
   const p=spawn(process.execPath,['--input-type=module','-e',script]);let out='';p.stdout.on('data',x=>out+=x);
   p.on('error',reject);p.on('close',code=>code===0?resolve(JSON.parse(out)):reject(Error('child failed '+code)));
 }));
 const results=await Promise.all(jobs);assert.equal(results.filter(x=>x.decision==='allow').length,2);assert.equal(act(f,'status').used,2);
});

test('native invocation is gated by shared session admission', async()=>{
 const f=fixture(2), root=process.cwd();
 const {evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 const registry={ [path.basename(root)]: {...f.grant,files:['README.md']} };
 const previousDir=process.env.LS_AGENT_ADMISSION_DIR,previousPin=process.env.LS_POLICY_SNAPSHOT;
 process.env.LS_AGENT_ADMISSION_DIR=f.dir;process.env.LS_POLICY_SNAPSHOT=f.snapshot;
 try {
  const id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  const event={conversationId:id,stepIdx:1,transcriptPath:path.join(os.homedir(),'.gemini/antigravity-cli/brain',id,'.system_generated/logs/transcript_full.jsonl'),toolCall:{id:'call_1',name:'invoke_subagent',args:{TypeName:'game-research',Prompt:'read README'}},workspacePaths:[root]};
  assert.equal(evaluate(event,registry).decision,'allow');
  assert.equal(evaluate(event,registry).decision,'deny');
  assert.equal(evaluate({toolCall:{name:'invoke_subagent',args:{subagents:['x','y']}},workspacePaths:[root]},registry).decision,'deny');
 } finally {
  if(previousDir===undefined)delete process.env.LS_AGENT_ADMISSION_DIR;else process.env.LS_AGENT_ADMISSION_DIR=previousDir;
  if(previousPin===undefined)delete process.env.LS_POLICY_SNAPSHOT;else process.env.LS_POLICY_SNAPSHOT=previousPin;
 }
});

test('capacity commands are scoped to an active task and valid limits',async()=>{
 const root=process.cwd(),f=fixture(),{evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 const registry={ [path.basename(root)]: {...f.grant,files:['README.md']} };
 const ev=command=>({toolCall:{name:'run_command',args:{CommandLine:command,Cwd:root}},workspacePaths:[root]});
 const base='tools/device-tests/agentctl capacity ';
 assert.equal(evaluate(ev(base+'status'),registry).decision,'allow');
 for(const command of ['set 1','set 16']) assert.equal(evaluate(ev(base+command),registry).decision,'deny');
 for(const command of ['set 0','set 17','set 2;id','set 2 extra']) assert.equal(evaluate(ev(base+command),registry).decision,'deny');
 assert.equal(evaluate(ev(base+'status'),{}).decision,'deny');
});

test('capability discovery exposes only status under an active task',async()=>{
 const root=process.cwd(),f=fixture(),{evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 const registry={ [path.basename(root)]: {...f.grant,files:['README.md']} };
 const ev=command=>({toolCall:{name:'run_command',args:{CommandLine:command,Cwd:root}},workspacePaths:[root]});
 const base='tools/device-tests/agentctl capabilities ';
 assert.equal(evaluate(ev(base+'status'),registry).decision,'allow');
 for(const command of ['scan','status extra','status;id']) assert.equal(evaluate(ev(base+command),registry).decision,'deny');
 assert.equal(evaluate(ev(base+'status'),{}).decision,'deny');
});

test('fresh monitored capacity limits admissions and responds to later resource changes',()=>{
 const f=fixture(4), sample=path.join(f.dir,'resources.json');
 const old=process.env.LS_RESOURCE_SNAPSHOT;process.env.LS_RESOURCE_SNAPSHOT=sample;
 const put=cap=>{fs.writeFileSync(sample,JSON.stringify({version:1,captured_at:Date.now()/1000,advice:{recommendation:{parallel_tasks_including_main:cap,unknowns:[]}}}),{mode:0o600});};
 try {
  put(2);assert.equal(act(f,'admit').decision,'allow');assert.equal(act(f,'admit').decision,'deny');
  put(3);assert.equal(act(f,'admit').decision,'allow');assert.equal(act(f,'admit').decision,'deny');
 } finally {if(old===undefined)delete process.env.LS_RESOURCE_SNAPSHOT;else process.env.LS_RESOURCE_SNAPSHOT=old;}
});

test('only the root conversation can alter session capacity',async()=>{
 const f=fixture(2),root=process.cwd(),{evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 const registry={ [path.basename(root)]: {...f.grant,files:['README.md']} };
 const previousDir=process.env.LS_AGENT_ADMISSION_DIR,previousPin=process.env.LS_POLICY_SNAPSHOT;
 process.env.LS_AGENT_ADMISSION_DIR=f.dir;process.env.LS_POLICY_SNAPSHOT=f.snapshot;
 const parent='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',child='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
 const ev=(id,name,args)=>({conversationId:id,stepIdx:1,transcriptPath:path.join(os.homedir(),'.gemini/antigravity-cli/brain',id || 'missing','.system_generated/logs/transcript_full.jsonl'),toolCall:{id:'call_1',name,args},workspacePaths:[root]});
 try {
  assert.equal(evaluate(ev(parent,'invoke_subagent',{TypeName:'game-research'}),registry).decision,'allow');
  const set={CommandLine:'tools/device-tests/agentctl capacity set 3',Cwd:root};
  assert.equal(evaluate(ev(child,'run_command',set),registry).decision,'deny');
  assert.equal(evaluate(ev(parent,'run_command',set),registry).decision,'allow');
  assert.equal(JSON.parse(fs.readFileSync(path.join(f.dir,'state.json'))).capacity,3);
  assert.equal(evaluate(ev(null,'run_command',set),registry).decision,'deny');
 } finally {
  if(previousDir===undefined)delete process.env.LS_AGENT_ADMISSION_DIR;else process.env.LS_AGENT_ADMISSION_DIR=previousDir;
  if(previousPin===undefined)delete process.env.LS_POLICY_SNAPSHOT;else process.env.LS_POLICY_SNAPSHOT=previousPin;
 }
});
