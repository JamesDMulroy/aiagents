'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path');
const {SessionTelemetry}=require('../src/session-telemetry.cjs');
test('incremental transcript handles CRLF, UTF-8 and partial trailing records',async()=>{
 const dir=fs.mkdtempSync(path.join(__dirname,'..','.tmp','telemetry-'));
 try{
  const file=path.join(dir,'rollout.jsonl'),reader=new SessionTelemetry();
  const one=JSON.stringify({type:'turn_context',payload:{model:'model-日本'}})+'\r\n';
  const two=JSON.stringify({type:'event_msg',payload:{type:'token_count',info:{last_token_usage:{total_tokens:25},total_token_usage:{total_tokens:42},model_context_window:100}}})+'\n';
  fs.writeFileSync(file,one+two.slice(0,30));
  const s={Id:'one',Provider:'codex',Transcript:file,State:'working'};
  assert.equal((await reader.read(s)).Model,'model-日本');
  fs.appendFileSync(file,two.slice(30));
  const result=await reader.read(s);
  assert.equal(result.ContextPct,25);assert.equal(result.Tokens,42);
  const frame=await reader.update({Sessions:[s],Left:[[{SessionId:'one',Depth:2,t:'old'}]]});
  assert.equal(frame.Left.length,1);assert.match(frame.Left[0][0].t,/model-日本/);
  assert.equal(reader.files.get(file).offset,fs.statSync(file).size);
 }finally{fs.rmSync(dir,{recursive:true,force:true});}
});

test('non-record JSON does not block later completion or the byte checkpoint',async()=>{
 const dir=fs.mkdtempSync(path.join(require('node:os').tmpdir(),'telemetry-'));
 try {
  const file=path.join(dir,'fixture.jsonl'),reader=new SessionTelemetry();
  fs.writeFileSync(file,'{"payload":{"type":"task_started"}}\nnull\nfalse\n42\n[]\n"日本"\n');
  const s={Id:'fake',Transcript:file};
  assert.equal((await reader.read(s)).State,'working');
  fs.appendFileSync(file,'{"payload":{"type":"task_complete"}}\n');
  assert.equal((await reader.read(s)).State,'idle');
  assert.equal(reader.files.get(file).offset,fs.statSync(file).size);
 }finally{fs.rmSync(dir,{recursive:true,force:true});}
});
