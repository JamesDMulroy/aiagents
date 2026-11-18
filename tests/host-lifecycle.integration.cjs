'use strict';
const pty=require('node-pty'),path=require('node:path'),fs=require('node:fs');
const root=path.resolve(__dirname,'..'),scratch=path.join(root,'.tmp','provider-parity','host-integration');
fs.mkdirSync(scratch,{recursive:true});
const owned=new Set();
async function run(label){
 const env={...process.env,LOCALAPPDATA:path.join(scratch,label)};
 for(const k of ['AIAGENTS_SILENT','AIAGENTS_HOSTED','AIAGENTS_HOST_PID','AIAGENTS_NO_PANEL','CODEX_SANDBOX','CLAUDECODE'])delete env[k];
 const launch=Buffer.from(`Write-Output '${label}_READY'`,'utf8').toString('base64');
 const proc=pty.spawn(process.execPath,[path.join(root,'bin','terminal-host.cjs'),'--launch-b64',launch],{cols:140,rows:50,env,cwd:root,useConpty:true,useConptyDll:true,conptyInheritCursor:false});
 owned.add(proc);fs.writeFileSync(path.join(scratch,label+'-pid.json'),JSON.stringify({pid:proc.pid,label}));
 let output='',sent=false;
 return await new Promise((resolve,reject)=>{
  const deadline=setTimeout(()=>{try{proc.kill();}catch{};reject(Error(label+' startup/exit exceeded the 45-second integration-test deadline'));},45000);
  proc.onData(s=>{output+=s;if(s.includes('\x1b[c'))proc.write('\x1b[?1;2c');if(!sent && output.includes(label+'_READY') && output.includes('Agents & usage')){sent=true;proc.write('exit\r');}});
  proc.onExit(({exitCode})=>{clearTimeout(deadline);try{proc.kill();}catch{};fs.writeFileSync(path.join(scratch,label+'.vtlog'),output);resolve({label,exitCode,ready:output.includes(label+'_READY'),footer:output.includes('Agents & usage'),pid:proc.pid});});
 });
}
Promise.all([run('FIRST'),run('SECOND')]).then(results=>{console.log(JSON.stringify(results));process.exit(results.every(r=>r.exitCode===0&&r.ready&&r.footer)?0:1);}).catch(e=>{for(const p of owned){try{p.kill();}catch{}}console.error(e);process.exit(1);});
