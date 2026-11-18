'use strict';
// Data adapter only. No shell, child process, terminal or UI operation.
const fs=require('node:fs'),path=require('node:path');
let input='';process.stdin.setEncoding('utf8');process.stdin.on('data',s=>input+=s);
process.stdin.on('end',()=>{
 try{
  const p=JSON.parse(input), event=p.hook_event_name, session=p.session_id;
  if(!session || !process.env.LOCALAPPDATA)return;
  const dir=path.join(process.env.LOCALAPPDATA,'AIAgents','sessions');fs.mkdirSync(dir,{recursive:true});
  const id=String(p.agent_id || session),safe=id.replace(/[^a-zA-Z0-9_-]/g,'_');
  const data={Provider:'codex',Id:id,ParentId:p.parent_thread_id || (p.agent_id && id!==session?session:null),Name:p.agent_type || '',Model:p.model || '',Cwd:p.cwd || '',Transcript:p.agent_transcript_path || p.transcript_path || null,Event:event,State:({UserPromptSubmit:'working',Stop:'idle',SubagentStart:'working',SubagentStop:'completed',SessionEnd:'closed',SessionStart:'ready'})[event] || event,TabPid:Number(process.env.AIAGENTS_OWNER_PID || 0),Instance:process.env.AIAGENTS_INSTANCE || '',At:new Date().toISOString()};
  const ev=String(event).replace(/[^a-zA-Z0-9_-]/g,'_');
  const file=path.join(dir,`codex-${safe}-${ev}.json`),temp=file+`.${process.pid}.tmp`;
  fs.writeFileSync(temp,JSON.stringify(data));fs.renameSync(temp,file);
 }catch(e){process.stderr.write(`AI PowerShell status adapter: ${e.message}\n`);process.exitCode=1;}
});
