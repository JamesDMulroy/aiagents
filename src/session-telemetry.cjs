'use strict';
const fs=require('node:fs');
// Incremental transcript adapter. Reads each byte once, keeps only current
// counters/model/status. The source transcript retains the complete history.
class SessionTelemetry {
 constructor(){this.files=new Map();}
 async read(session){
  if(!session.Transcript)return session;
  const file=session.Transcript;let state=this.files.get(file);
  let stat;try{stat=await fs.promises.stat(file);}catch{return session;}
  if(!state || stat.size<state.offset){state={offset:0,values:{}};this.files.set(file,state);}
  if(stat.size===state.offset)return {...session,...state.values};
  // Count UTF-8 bytes, including newlines, rather than StreamReader's buffered
  // position. An incomplete final JSON record is retried on the next refresh.
  let consumed=0,pending=Buffer.alloc(0);
  const stream=fs.createReadStream(file,{start:state.offset,end:stat.size-1});
  try{
   for await(const chunk of stream){
    pending=Buffer.concat([pending,chunk]);let end;
    while((end=pending.indexOf(10))!==-1){
    const line=pending.subarray(0,end).toString('utf8');
    consumed+=end+1;pending=pending.subarray(end+1);
    let record;try{record=JSON.parse(line);}catch{continue;}
    if(!record || typeof record!=='object' || Array.isArray(record))continue;
    const p=record.payload || {};
    if(record.type==='turn_context' && p.model)state.values.Model=p.model;
    if(p.type==='task_started')state.values.State='working';
    if(p.type==='task_complete' || p.type==='task_completed')state.values.State='idle';
    if(p.type==='token_count' && p.info){
     const info=p.info,used=info.last_token_usage?.total_tokens,window=info.model_context_window;
     state.values.Tokens=info.total_token_usage?.total_tokens ?? null;
     if(used!=null && window>0)state.values.ContextPct=Math.round(100*used/window);
    }
    }
   }
  }finally{stream.destroy();}
  state.offset=Math.min(stat.size,state.offset+consumed);
  return {...session,...state.values};
 }
 async update(frame){
  const active=new Set((frame.Sessions || []).map(s=>s.Transcript).filter(Boolean));
  for(const file of this.files.keys())if(!active.has(file))this.files.delete(file);
  const sessions=await Promise.all((frame.Sessions || []).map(s=>this.read(s)));
  const byId=new Map(sessions.map(s=>[s.Id,s]));
  const left=(frame.Left || []).map(row=>{
    const original=row.find(s=>s.SessionId),s=byId.get(original?.SessionId);
    if(!s)return row;
    return [{c:'DarkCyan',t:`    ${'  '.repeat(original.Depth || 0)}${s.Provider} ${s.Name || s.Id} ${s.Model || ''} [${s.State}]`},
    {c:'Green',t:s.ContextPct!=null?` ${s.ContextPct}% ctx`:''},
    {c:'Gray',t:s.Tokens!=null?` ${s.Tokens} tokens`:''},
    {c:'Gray',t:s.CostUsd!=null?` $${s.CostUsd}`:''},
    {c:'DarkGray',t:s.Cwd?` ${s.Cwd}`:''}];
  });
  return {...frame,Sessions:sessions,Left:left};
 }
}
module.exports={SessionTelemetry};
