'use strict';
// Relay mode, headless: the host runs under node-pty (pty-in-pty, no window)
// with a fake CLI. Nothing here opens a window or touches a real AI session.
const test=require('node:test'),assert=require('node:assert/strict');
const path=require('node:path'),fs=require('node:fs'),os=require('node:os');
const pty=require('node-pty');
const {Terminal}=require('@xterm/headless');
const root=path.resolve(__dirname,'..'),host=path.join(root,'bin','terminal-host.cjs'),fake=path.join(__dirname,'fixtures-fake-cli.cjs');
const strip=s=>s.replace(/\x1b\[[0-9;?]*[A-Za-z]/g,'').replace(/\x1b\][^\x07]*\x07/g,'');
const stamp=/\d\d:\d\d:\d\d/;
function run({fakeArgs=[],extraEnv={},spec,hostArgs,cols=100,rows=30,onData}={}){
 const scratch=fs.mkdtempSync(path.join(os.tmpdir(),'aiagents-relay-'));
 const env={...process.env,LOCALAPPDATA:scratch,...extraEnv};
 for(const k of ['AIAGENTS_SILENT','AIAGENTS_HOSTED','AIAGENTS_NO_TIMESTAMPS','CODEX_SANDBOX','CLAUDECODE'])if(!(k in extraEnv))delete env[k];
 const b64=Buffer.from(JSON.stringify(spec||[process.execPath,fake,...fakeArgs]),'utf8').toString('base64');
 const proc=pty.spawn(process.execPath,[host,...(hostArgs||['--relay-b64',b64])],{cols,rows,env,cwd:root,useConpty:true,useConptyDll:true,conptyInheritCursor:false});
 return new Promise((resolve,reject)=>{
  let output='',sent=false;
  const deadline=setTimeout(()=>{try{proc.kill();}catch{}reject(Error('relay test exceeded 40 s\n'+strip(output).slice(-600)));},40000);
  proc.onData(s=>{
   output+=s;
   if(s.includes('\x1b[c'))proc.write('\x1b[?1;2c');
   if(onData)onData(s,output,proc);
   if(!sent&&strip(output).includes('READY>')){sent=true;proc.write('hi there\r');}
  });
  proc.onExit(({exitCode})=>{clearTimeout(deadline);fs.rmSync(scratch,{recursive:true,force:true});resolve({exitCode,output});});
 });
}
async function replay(output,cols=100,rows=30){
 const t=new Terminal({cols,rows,allowProposedApi:true,scrollback:2000});
 await new Promise(r=>t.write(output,r));
 const b=t.buffer.active,lines=[];
 for(let i=0;i<b.length;i++)lines.push(b.getLine(i).translateToString(true));
 const alt=t.buffer.active===t.buffer.alternate;t.dispose();return {lines,alt};
}
test('relay: stamps bullets, passes input, propagates exit code 7, writes history',async()=>{
 const {exitCode,output}=await run({fakeArgs:['a b','','q"x',"it's"]});
 assert.equal(exitCode,7);
 const {lines,alt}=await replay(output);
 assert.equal(alt,false,'alternate screen must be left on exit');
 const text=lines.join('\n');
 assert.match(text,/● \d\d:\d\d:\d\d hello from the fake cli/);
 assert.match(text,/• \d\d:\d\d:\d\d codex style bullet/);
 assert.match(text,/● \d\d:\d\d:\d\d you typed: hi there/,'input reached the child');
 assert.doesNotMatch(text,/· \d\d:\d\d:\d\d/,'spinner glyph is not stamped');
 assert.match(text,/ARGS=\["a b","","q\\"x","it's"\]/,'arguments pass through exactly');
 // history written on exit: the stamped rows appear after the alternate screen was left
 const tail=output.slice(output.lastIndexOf('\x1b[?1049l'));
 assert.match(strip(tail),/● \d\d:\d\d:\d\d hello from the fake cli/);
 assert.match(strip(tail),/you typed: hi there/);
 assert.ok(/\x1b\[\?25h/.test(tail),'cursor restored');
});
test('relay: AIAGENTS_NO_TIMESTAMPS=1 leaves rows unstamped',async()=>{
 const {exitCode,output}=await run({extraEnv:{AIAGENTS_NO_TIMESTAMPS:'1'}});
 assert.equal(exitCode,7);
 const {lines}=await replay(output);
 const text=lines.join('\n');
 assert.match(text,/● hello from the fake cli/);
 assert.doesNotMatch(text,stamp);
});
test('relay: child exit code other than 7 propagates (0 and 3)',async()=>{
 for(const code of [0,3]){
  const {exitCode}=await run({extraEnv:{FAKE_EXIT:String(code)}});
  assert.equal(exitCode,code);
 }
});
test('relay: child sees AIAGENTS_RELAY_ACTIVE and a full-height-minus-stamp PTY',async()=>{
 try{
  const {output}=await run({extraEnv:{FAKE_MODE:'probe'},cols:100,rows:30});
  const m=/PROBE 1 (\d+)x(\d+)/.exec(strip(output));
  assert.ok(m,'probe output');
  assert.equal(Number(m[1]),100-1-9,'viewport minus rail minus stamp width');
  assert.equal(Number(m[2]),30,'full height, no footer rows');
 }finally{}
});
test('relay: Ctrl+C reaches the child as a byte',async()=>{
 try{
  let sent=false;
  const {exitCode}=await run({extraEnv:{FAKE_MODE:'ctrlc'},onData:(s,out,proc)=>{if(!sent&&strip(out).includes('READY>')){sent=true;proc.write('\x03');}}});
  assert.equal(exitCode,42);
 }finally{}
});
test('relay: rejects a malformed encoded command',async()=>{
 const {exitCode}=await run({hostArgs:['--relay-b64','not base64!']});
 assert.notEqual(exitCode,0);
});
// node-pty's native reader can keep this process referenced after every host
// has exited; end the runtime once the reporter has had time to flush.
test.after(()=>{setTimeout(()=>process.exit(process.exitCode||0),1500).unref();});
