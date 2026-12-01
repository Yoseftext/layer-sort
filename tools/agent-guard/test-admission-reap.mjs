import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { admissionControl } from '../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs';

const rootId='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', child='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const stamp='Created At: 2026-11-29T15:09:29+02:00\nCompleted At: 2026-11-29T15:09:29+02:00\n'.repeat(2);
const planner=(i,name,args)=>({step_index:i,source:'MODEL',type:'PLANNER_RESPONSE',status:'DONE',tool_calls:[{name,args}]});
const result=(i,content)=>({step_index:i,source:'MODEL',type:'GENERIC',status:'DONE',content});
const records=()=>[
 planner(2,'invoke_subagent',{Prompt:'read',Role:'reader',TypeName:'worker'}),
 result(3,stamp+'Created the following subagent:\n'+JSON.stringify({conversationId:child,logAbsoluteUri:`file:///root/.gemini/antigravity-cli/brain/${child}/.system_generated/logs/transcript.jsonl`,workspaceUris:['file:///tmp/workspace']})+'\nThe subagent will send you a message when it has completed its task or requires guidance. There is no need to poll for its response.'),
 planner(6,'manage_subagents',{Action:'kill',ConversationIds:[child]}),
 result(7,stamp+'Successfully killed 1 subagent(s) and their descendants.\nKilled roles: reader')
];
function setup() {
 const previous=process.env.HOME;const home=fs.mkdtempSync(path.join(os.tmpdir(),'ls-reap-'));process.env.HOME=home;
 const dir=path.join(home,'admission');fs.mkdirSync(dir,{mode:0o700});const snapshot=path.join(home,'snapshot');fs.mkdirSync(snapshot,{mode:0o700});
 const grant={files:['README.md','AGENTS.md'],sessionId:'session-id',expiresAt:new Date(Date.now()+600000).toISOString()};
 fs.writeFileSync(path.join(dir,'state.json'),JSON.stringify({snapshot,sessionId:grant.sessionId,expiresAt:grant.expiresAt,capacity:3,used:0}),{mode:0o600});
 const log=path.join(home,'.gemini/antigravity-cli/brain',rootId,'.system_generated/logs/transcript_full.jsonl');fs.mkdirSync(path.dirname(log),{recursive:true,mode:0o700});
 const write=(r)=>fs.writeFileSync(log,r.map(x=>JSON.stringify(x)).join('\n')+'\n',{mode:0o600});
 const event=(i,id,actor=rootId)=>({conversationId:actor,stepIdx:i,toolCall:{id},transcriptPath:log});
 const call=(action,value,actor=rootId)=>admissionControl(dir,snapshot,grant,action,value,actor);
 const release=()=>{if(previous===undefined)delete process.env.HOME;else process.env.HOME=previous;fs.rmSync(home,{recursive:true,force:true});};
 return {call,event,write,release,log,home,dir,snapshot,grant};
}
function invoke(f) { return f.call('admit',f.event(3,'call_11')); }
function closing(f) { return f.call('preKill',{...f.event(7,'call_12'),targetIds:[child]}); }
function post(f) { return f.call('postKill',{...f.event(7,'call_12'),targetIds:[child],error:''}); }

test('confirmed direct leaf kill is released only after matching post and complete transcript',()=>{
 const f=setup();try {
  f.write(records().slice(0,2)); assert.equal(invoke(f).decision,'allow');
  assert.equal(closing(f).decision,'allow'); assert.equal(post(f).decision,'allow');
  assert.equal(f.call('status').used,1);
  f.write(records()); assert.equal(f.call('status').used,0); assert.equal(f.call('status').used,0);
  assert.equal(f.call('admit',f.event(9,'call_14')).decision,'allow'); assert.equal(f.call('status').used,1);
 } finally {f.release();}
});
test('closing child cannot invoke, and preexisting nested reservation prevents reap',()=>{
 const f=setup();try {
  f.write(records());assert.equal(invoke(f).decision,'allow');assert.equal(closing(f).decision,'allow');
  assert.equal(f.call('admit',f.event(5,'call_13',child),child).decision,'deny');
  assert.equal(post(f).decision,'allow');assert.equal(f.call('status').used,0);
 }finally{f.release();}
 const g=setup();try {
  g.write(records());assert.equal(invoke(g).decision,'allow');
  assert.equal(g.call('admit',g.event(5,'call_13',child),child).decision,'allow');
  assert.equal(closing(g).decision,'deny');assert.equal(g.call('status').used,2);
 }finally{g.release();}
});
test('missing or mismatched post, failed kill and malformed transcript never release',()=>{
 for(const mode of ['missing','wrong-id','wrong-step','wrong-target','error','partial','badcount','symlink']) {
  const f=setup();try {
   f.write(records());assert.equal(invoke(f).decision,'allow');assert.equal(closing(f).decision,'allow');
   if(mode==='wrong-id')assert.equal(f.call('postKill',{...f.event(7,'call_99'),targetIds:[child],error:''}).decision,'deny');
   else if(mode==='wrong-step')assert.equal(f.call('postKill',{...f.event(8,'call_12'),targetIds:[child],error:''}).decision,'deny');
   else if(mode==='wrong-target')assert.equal(f.call('postKill',{...f.event(7,'call_12'),targetIds:[rootId],error:''}).decision,'deny');
   else if(mode==='error')assert.equal(f.call('postKill',{...f.event(7,'call_12'),targetIds:[child],error:'failed'}).decision,'deny');
   else if(mode!=='missing') assert.equal(post(f).decision,'allow');
   if(mode==='partial')fs.writeFileSync(f.log,'{',{mode:0o600});
   if(mode==='badcount'){const r=records();r[3].content=r[3].content.replace('killed 1','killed 2');f.write(r);}
   if(mode==='symlink'){fs.renameSync(f.log,f.log+'.old');fs.symlinkSync(f.log+'.old',f.log);}
   assert.equal(f.call('status').used,1,mode);
  } finally {f.release();}
 }
});
test('only root may mark a single uniquely resolved direct child closing',()=>{
 const f=setup();try {
  f.write(records());assert.equal(invoke(f).decision,'allow');
  assert.equal(f.call('preKill',{...f.event(7,'call_12',child),targetIds:[child]},child).decision,'deny');
  assert.equal(f.call('preKill',{...f.event(7,'call_12'),targetIds:[child,rootId]}).decision,'deny');
  assert.equal(f.call('preKill',{...f.event(7,'call_12'),targetIds:[rootId]}).decision,'deny');
  assert.equal(f.call('status').used,1);
 }finally{f.release();}
});


test('racing a nested invoke against closing never both admits and closes',async()=>{
 const f=setup();try {
  f.write(records());assert.equal(invoke(f).decision,'allow');
  const moduleUrl=new URL('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs',import.meta.url).href;
  const ops=[['preKill',{...f.event(7,'call_12'),targetIds:[child]},rootId],['admit',f.event(5,'call_13',child),child]];
  const jobs=ops.map(([action,value,actor])=>new Promise((resolve,reject)=>{
   const source=`import {admissionControl} from ${JSON.stringify(moduleUrl)}; console.log(JSON.stringify(admissionControl(${JSON.stringify(f.dir)},${JSON.stringify(f.snapshot)},${JSON.stringify(f.grant)},${JSON.stringify(action)},${JSON.stringify(value)},${JSON.stringify(actor)})));`;
   const p=spawn(process.execPath,['--input-type=module','-e',source],{env:{...process.env,HOME:f.home}});let out='';p.stdout.on('data',x=>out+=x);p.on('error',reject);p.on('close',code=>code===0?resolve(JSON.parse(out)):reject(Error('subprocess failed '+code)));
  }));
  const [close,nested]=await Promise.all(jobs);
  assert.notEqual(close.decision,nested.decision);
  assert.equal(f.call('status').used,nested.decision==='allow'?2:1);
 }finally{f.release();}
});

test('native pre and post hook payloads reserve, close, and confirm through policy',async()=>{
 const f=setup(),oldDir=process.env.LS_AGENT_ADMISSION_DIR,oldPin=process.env.LS_POLICY_SNAPSHOT;
 process.env.LS_AGENT_ADMISSION_DIR=f.dir;process.env.LS_POLICY_SNAPSHOT=f.snapshot;
 const root=process.cwd(),registry={[path.basename(root)]:{...f.grant,taskId:'TASK-TEST',files:[]}};
 const {evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 try {
  f.write(records());
  const invokeEvent={...f.event(3,'call_11'),hookEventName:'PreToolUse',workspacePaths:[root],toolCall:{id:'call_11',name:'invoke_subagent',args:{TypeName:'worker'}}};
  assert.equal(evaluate(invokeEvent,registry).decision,'allow');
  const killEvent={...f.event(7,'call_12'),hookEventName:'PreToolUse',workspacePaths:[root],toolCall:{id:'call_12',name:'manage_subagents',args:{Action:'kill',ConversationIds:[child]}}};
  assert.equal(evaluate(killEvent,registry).decision,'allow');
  assert.equal(f.call('status').used,1);
  assert.deepEqual(evaluate({...killEvent,hookEventName:'PostToolUse',error:''},registry),{});
  assert.equal(f.call('status').used,0);
 }finally {
  if(oldDir===undefined)delete process.env.LS_AGENT_ADMISSION_DIR;else process.env.LS_AGENT_ADMISSION_DIR=oldDir;
  if(oldPin===undefined)delete process.env.LS_POLICY_SNAPSHOT;else process.env.LS_POLICY_SNAPSHOT=oldPin;
  f.release();
 }
});

test('identified direct child loses future hook access when its tracked kill begins',async()=>{
 const f=setup(),oldDir=process.env.LS_AGENT_ADMISSION_DIR,oldPin=process.env.LS_POLICY_SNAPSHOT;
 process.env.LS_AGENT_ADMISSION_DIR=f.dir;process.env.LS_POLICY_SNAPSHOT=f.snapshot;
 const root=process.cwd(),registry={[path.basename(root)]:{...f.grant,taskId:'TASK-TEST',files:[]}};
 const {evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 const event=(actor)=>({conversationId:actor,stepIdx:10,transcriptPath:path.join(f.home,'.gemini/antigravity-cli/brain',actor,'.system_generated/logs/transcript_full.jsonl'),hookEventName:'PreToolUse',workspacePaths:[root],toolCall:{id:'call_20',name:'manage_task',args:{}}});
 try {
  f.write(records());assert.equal(invoke(f).decision,'allow');
  assert.equal(evaluate(event(child),registry).decision,'allow');
  assert.equal(closing(f).decision,'allow');
  for (const name of ['manage_task','write_file','run_command','invoke_subagent']) {
   const denied=evaluate({...event(child),toolCall:{id:'call_20',name,args:{}}},registry);
   assert.equal(denied.decision,'deny',name);assert.match(denied.reason,/authorization revoked/);
  }
  assert.equal(evaluate(event(rootId),registry).decision,'allow');
  assert.equal(evaluate({...event(child),conversationId:undefined},registry).decision,'deny');
  assert.equal(post(f).decision,'allow');assert.equal(f.call('status').used,0);
  assert.equal(evaluate(event(child),registry).decision,'deny');
  fs.writeFileSync(path.join(f.dir,'state.json'),'{');
  assert.equal(evaluate(event(rootId),registry).decision,'deny');
 }finally{
  if(oldDir===undefined)delete process.env.LS_AGENT_ADMISSION_DIR;else process.env.LS_AGENT_ADMISSION_DIR=oldDir;
  if(oldPin===undefined)delete process.env.LS_POLICY_SNAPSHOT;else process.env.LS_POLICY_SNAPSHOT=oldPin;
  f.release();
 }
});

test('optional native child scope restricts future calls, expires, and can be revoked',async()=>{
 const f=setup(),oldDir=process.env.LS_AGENT_ADMISSION_DIR,oldPin=process.env.LS_POLICY_SNAPSHOT;
 process.env.LS_AGENT_ADMISSION_DIR=f.dir;process.env.LS_POLICY_SNAPSHOT=f.snapshot;
 const root=process.cwd(),grant={...f.grant,taskId:'TASK-TEST',files:['README.md','AGENTS.md']};
 const registry={[path.basename(root)]:grant}, {evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 const event=(actor,name,args={})=>({conversationId:actor,stepIdx:10,transcriptPath:path.join(f.home,'.gemini/antigravity-cli/brain',actor,'.system_generated/logs/transcript_full.jsonl'),hookEventName:'PreToolUse',workspacePaths:[root],toolCall:{id:'call_20',name,args}});
 const bind=(actor= rootId, files=['README.md'],seconds=60)=>({ ...event(actor,'run_command',{CommandLine:['tools/device-tests/agentctl','child-scope','bind',child,String(seconds),...files].join(' '),Cwd:root}) });
 try {
  const rec=records();rec[0].tool_calls[0].args.TypeName='implementer';f.write(rec);assert.equal(invoke(f).decision,'allow');
  assert.equal(evaluate(bind(child),registry).decision,'deny');
  assert.equal(evaluate(bind(rootId,['outside.txt']),registry).decision,'deny');
  assert.equal(evaluate(bind(),registry).decision,'allow');
  // Simulate the native PreToolUse event above, then execute the real wrapper
  // against the pinned policy. This is not a native Antigravity acceptance test.
  const scripts=path.join(f.snapshot,'scripts');fs.mkdirSync(scripts,{mode:0o700});
  fs.copyFileSync(path.join(root,'.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs'),path.join(scripts,'policy.mjs'));
  fs.copyFileSync(path.join(root,'.agents/plugins/layer-sort-agent-kit/scripts/admission-evidence.mjs'),path.join(scripts,'admission-evidence.mjs'));
  fs.writeFileSync(path.join(scripts,'task-grants.json'),JSON.stringify(registry),{mode:0o600});
  const {spawnSync}=await import('node:child_process');
  const wrapped=spawnSync('tools/device-tests/agentctl',['child-scope','bind',child,'60','README.md'],{cwd:root,encoding:'utf8',env:{...process.env,HOME:f.home}});
  assert.equal(wrapped.status,0,wrapped.stdout+wrapped.stderr);
  assert.deepEqual(JSON.parse(wrapped.stdout).scope.files,['README.md']);
  assert.equal(evaluate(event(child,'write_file',{Path:path.join(root,'README.md'),Content:'x'}),registry).decision,'allow');
  for(const [name,args] of [['write_file',{Path:path.join(root,'AGENTS.md'),Content:'x'}],['run_command',{CommandLine:'pwd',Cwd:root}],['manage_task',{Action:'send_input'}],['invoke_subagent',{TypeName:'worker'}]])
   assert.equal(evaluate(event(child,name,args),registry).decision,'deny',name);
  assert.equal(evaluate(event(rootId,'manage_task'),registry).decision,'allow');
  assert.equal(evaluate(bind(),registry).decision,'deny');
  const revoke=event(rootId,'run_command',{CommandLine:`tools/device-tests/agentctl child-scope revoke ${child}`,Cwd:root});
  assert.equal(evaluate(revoke,registry).decision,'allow');
  const revoked=spawnSync('tools/device-tests/agentctl',['child-scope','revoke',child],{cwd:root,encoding:'utf8',env:{...process.env,HOME:f.home}});
  assert.equal(revoked.status,0,revoked.stdout+revoked.stderr);
  assert.equal(JSON.parse(revoked.stdout).scope.revoked,true);
  assert.equal(evaluate(event(child,'manage_task'),registry).decision,'deny');
 }finally{
  if(oldDir===undefined)delete process.env.LS_AGENT_ADMISSION_DIR;else process.env.LS_AGENT_ADMISSION_DIR=oldDir;
  if(oldPin===undefined)delete process.env.LS_POLICY_SNAPSHOT;else process.env.LS_POLICY_SNAPSHOT=oldPin;
  f.release();
 }
});

test('scope binding rejects unverified or nested children and write grants to reviewers',async()=>{
 const f=setup(),oldDir=process.env.LS_AGENT_ADMISSION_DIR,oldPin=process.env.LS_POLICY_SNAPSHOT;
 process.env.LS_AGENT_ADMISSION_DIR=f.dir;process.env.LS_POLICY_SNAPSHOT=f.snapshot;
 const root=process.cwd(),grant={...f.grant,taskId:'TASK-TEST'},registry={[path.basename(root)]:grant};
 const {evaluate}=await import('../../.agents/plugins/layer-sort-agent-kit/scripts/policy.mjs');
 const event=(actor,command)=>({conversationId:actor,stepIdx:10,transcriptPath:path.join(f.home,'.gemini/antigravity-cli/brain',actor,'.system_generated/logs/transcript_full.jsonl'),hookEventName:'PreToolUse',workspacePaths:[root],toolCall:{id:'call_20',name:'run_command',args:{CommandLine:command,Cwd:root}}});
 const cmd=(id,files='')=>`tools/device-tests/agentctl child-scope bind ${id} 60${files}`;
 try {
  const rec=records();rec[0].tool_calls[0].args.TypeName='reviewer';f.write(rec.slice(0,1));assert.equal(invoke(f).decision,'allow');
  assert.equal(evaluate(event(rootId,cmd(child)),registry).decision,'deny');
  f.write([...rec,rec[1]]);assert.equal(evaluate(event(rootId,cmd(child)),registry).decision,'deny');
  f.write(rec);assert.equal(evaluate(event(rootId,cmd(rootId)),registry).decision,'deny');
  assert.equal(evaluate(event(rootId,cmd(child).replace(' 60',' 601')),registry).decision,'deny');
  assert.equal(evaluate(event(rootId,cmd(child,' README.md')),registry).decision,'deny');
  assert.equal(evaluate(event(rootId,cmd(child)),registry).decision,'allow');
  const statePath=path.join(f.dir,'state.json'),state=JSON.parse(fs.readFileSync(statePath));
  state.reservations[0].scope.expiresAt=new Date(Date.now()-1000).toISOString();fs.writeFileSync(statePath,JSON.stringify(state));
  assert.equal(evaluate({...event(child,'pwd'),toolCall:{id:'call_20',name:'manage_task',args:{}}},registry).decision,'deny');
 }finally{
  if(oldDir===undefined)delete process.env.LS_AGENT_ADMISSION_DIR;else process.env.LS_AGENT_ADMISSION_DIR=oldDir;
  if(oldPin===undefined)delete process.env.LS_POLICY_SNAPSHOT;else process.env.LS_POLICY_SNAPSHOT=oldPin;
  f.release();
 }
 const g=setup();try {
  g.write(records());assert.equal(invoke(g).decision,'allow');assert.equal(g.call('admit',g.event(5,'call_13',child),child).decision,'allow');
  const value={...g.event(7,'call_12'),targetId:child,seconds:60,files:[]};
  assert.equal(g.call('bindChild',value).decision,'deny');
 }finally{g.release();}
});

test('child-scope wrapper does not bind without the native hook',async()=>{
 const {spawnSync}=await import('node:child_process');
 const env={...process.env,LS_POLICY_SNAPSHOT:path.resolve('.agents/plugins/layer-sort-agent-kit')};
 delete env.LS_AGENT_ADMISSION_DIR;
 const result=spawnSync('tools/device-tests/agentctl',['child-scope','bind',child,'60'],{encoding:'utf8',env});
 assert.notEqual(result.status,0);
 assert.equal(JSON.parse(result.stdout).decision,'deny');
});

test('write scope is restricted to the six reviewed specialist types',()=>{
 for(const type of ['implementer','game-research','agent-platform','creative-director','level-engineer','compatibility-repair','reviewer','engineering-auditor','visual-auditor']) {
  const f=setup();try {
   const rec=records();rec[0].tool_calls[0].args.TypeName=type;f.write(rec);assert.equal(invoke(f).decision,'allow');
   const value={...f.event(7,'call_12'),targetId:child,seconds:60,files:['README.md']};
   const expected=['reviewer','engineering-auditor','visual-auditor'].includes(type)?'deny':'allow';
   assert.equal(f.call('bindChild',value).decision,expected,type);
  }finally{f.release();}
 }
});

test('nested verified leaf kill releases its reservation, then its parent can be reaped and capacity reused',()=>{
 const f=setup(), grandchild='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
 try {
  f.write(records()); assert.equal(invoke(f).decision,'allow');
  const log=path.join(f.home,'.gemini/antigravity-cli/brain',child,'.system_generated/logs/transcript_full.jsonl');
  fs.mkdirSync(path.dirname(log),{recursive:true,mode:0o700});
  const nested=records().map(x=>JSON.parse(JSON.stringify(x).replaceAll(child,grandchild)));
  fs.writeFileSync(log,nested.map(x=>JSON.stringify(x)).join('\n')+'\n',{mode:0o600});
  const ev=(i,id)=>({conversationId:child,stepIdx:i,toolCall:{id},transcriptPath:log});
  assert.equal(f.call('admit',ev(3,'call_21'),child).decision,'allow');
  assert.equal(closing(f).decision,'deny');
  assert.equal(f.call('preKill',{...ev(7,'call_22'),targetIds:[grandchild]},child).decision,'allow');
  assert.equal(f.call('status').used,2);
  assert.equal(f.call('postKill',{...ev(7,'call_22'),targetIds:[grandchild],error:''},child).decision,'allow');
  assert.equal(f.call('status').used,1);
  assert.equal(closing(f).decision,'allow'); assert.equal(post(f).decision,'allow');
  assert.equal(f.call('status').used,0);
  assert.equal(f.call('admit',f.event(9,'call_14')).decision,'allow');
 } finally { f.release(); }
});

test('a reaped nested leaf slot may be reused while parent remains active',()=>{
 const f=setup(), grandchild='cccccccc-cccc-4ccc-8ccc-cccccccccccc';
 try {
  f.write(records()); assert.equal(invoke(f).decision,'allow');
  const log=path.join(f.home,'.gemini/antigravity-cli/brain',child,'.system_generated/logs/transcript_full.jsonl');
  fs.mkdirSync(path.dirname(log),{recursive:true,mode:0o700});
  const nested=records().map(x=>JSON.parse(JSON.stringify(x).replaceAll(child,grandchild)));
  fs.writeFileSync(log,nested.map(x=>JSON.stringify(x)).join('\n')+'\n',{mode:0o600});
  const ev=(i,id)=>({conversationId:child,stepIdx:i,toolCall:{id},transcriptPath:log});
  assert.equal(f.call('admit',ev(3,'call_21'),child).decision,'allow');
  assert.equal(f.call('preKill',{...ev(7,'call_22'),targetIds:[grandchild]},child).decision,'allow');
  assert.equal(f.call('postKill',{...ev(7,'call_22'),targetIds:[grandchild],error:'failure'},child).decision,'deny');
  assert.equal(f.call('status').used,2);
  assert.equal(f.call('postKill',{...ev(7,'call_22'),targetIds:[grandchild],error:''},child).decision,'allow');
  assert.equal(f.call('status').used,1);
  assert.equal(f.call('admit',ev(9,'call_23'),child).decision,'allow');
  assert.equal(f.call('status').used,2); assert.equal(closing(f).decision,'deny');
 } finally { f.release(); }
});
