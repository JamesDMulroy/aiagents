'use strict';
// The application owns a single ConPTY and composes its footer in the SAME
// console. No wt.exe, pane commands, UI automation, or focus manipulation.
const fs=require('node:fs'),path=require('node:path'),readline=require('node:readline');
const {spawn}=require('node:child_process');
const {Terminal}=require('@xterm/headless');
const pty=require('node-pty');
const {footerRows,layout,terminalRows,bufferRows,clean}=require('../src/terminal-layout.cjs');
const {TerminalHistory}=require('../src/terminal-history.cjs');
const {RowStamper,WIDTH:STAMP_WIDTH,detectBullet}=require('../src/terminal-timestamps.cjs');
const {SessionTelemetry}=require('../src/session-telemetry.cjs');
const {TerminalInput}=require('../src/terminal-input.cjs');
const telemetry=new SessionTelemetry();
const root=path.resolve(__dirname,'..');
function resolvePwsh(){
 const configured=process.env.AIAGENTS_PWSH,fallback=path.join(process.env.ProgramFiles||'','PowerShell','7','pwsh.exe');
 return configured&&fs.existsSync(configured)?configured:fs.existsSync(fallback)?fallback:'pwsh.exe';
}
const pwsh=resolvePwsh();
const args=process.argv.slice(2),smoke=args.includes('--smoke');
const launchIndex=args.indexOf('--launch-b64');
if(launchIndex!==-1){
 if(launchIndex+1>=args.length || !/^[A-Za-z0-9+/]+={0,2}$/.test(args[launchIndex+1]))throw Error('Invalid encoded launch command.');
 const command=Buffer.from(args[launchIndex+1],'base64').toString('utf8');
 args.splice(launchIndex,2,'-Launch',command);
}
// Relay mode: run ONE executable (an AI CLI) directly in the ConPTY, full height,
// no shell, no footer. --relay-b64 <base64 JSON [exe,...args]> is the safe encoding
// (exact args, empty strings, quotes); --relay-env reads the same JSON from
// AIAGENTS_RELAY_SPEC_B64 (long prompts); --relay <exe> [args...] is the plain form.
let relaySpec=null;
{
 const b64=args.indexOf('--relay-b64'),viaEnv=args.indexOf('--relay-env'),plain=args.indexOf('--relay');
 const decode=t=>{
  if(!/^[A-Za-z0-9+/]+={0,2}$/.test(t||''))throw Error('Invalid encoded relay command.');
  const v=JSON.parse(Buffer.from(t,'base64').toString('utf8'));
  if(!Array.isArray(v)||!v.length||v.some(x=>typeof x!=='string'))throw Error('Invalid relay command.');
  return v;
 };
 if(b64!==-1)relaySpec=decode(args[b64+1]);
 else if(viaEnv!==-1){relaySpec=decode(process.env.AIAGENTS_RELAY_SPEC_B64);delete process.env.AIAGENTS_RELAY_SPEC_B64;}
 else if(plain!==-1){relaySpec=args.slice(plain+1);if(!relaySpec.length)throw Error('--relay needs an executable.');}
}
const relay=relaySpec!==null;
if(!smoke && (!process.stdin.isTTY || !process.stdout.isTTY))throw Error('AI PowerShell host requires its existing interactive console.');
let cols=smoke?100:process.stdout.columns, height=smoke?30:process.stdout.rows;
let viewportWidth=Math.max(1,cols-1);
// Timestamps are inserted by this host after the bullet (on by default; set
// AIAGENTS_NO_TIMESTAMPS=1 to disable). The PTY/xterm is STAMP_WIDTH columns
// narrower than the viewport so a stamped row never truncates the AI's text.
const stamper=process.env.AIAGENTS_NO_TIMESTAMPS==='1'?null:new RowStamper();
const termWidth=()=>stamper&&viewportWidth>STAMP_WIDTH+20?viewportWidth-STAMP_WIDTH:viewportWidth;
let frame=null, offset=0, expanded=false, hidden=relay, previous=[],pending=false,closed=false,feedBusy=false;
let geometry=layout(height,relay?0:1,false,relay),term=new Terminal({cols:termWidth(),rows:geometry.shell,allowProposedApi:true,scrollback:0});
let cursorVisible=true;
for(const final of ['h','l'])term.parser.registerCsiHandler({prefix:'?',final},params=>{if(params.includes(25))cursorVisible=final==='h';return false;});
const state=path.join(process.env.LOCALAPPDATA,'AIAgents','hosts');fs.mkdirSync(state,{recursive:true});
const env={...process.env,AIAGENTS_HOST_PID:String(process.pid),AIAGENTS_HOSTED:'1',AIAGENTS_NO_PANEL:'1',AIAGENTS_INSTANCE:require('node:crypto').randomUUID()};
if(relay){
 // The CLI belongs to the tab that launched it: keep that tab's identity.
 for(const k of ['AIAGENTS_HOST_PID','AIAGENTS_HOSTED','AIAGENTS_NO_PANEL','AIAGENTS_INSTANCE'])delete env[k];
 env.AIAGENTS_RELAY_ACTIVE='1';env.AIAGENTS_HOST_PID=String(process.pid);
}else{
 for(const k of ['AI_TAB','AIAGENTS_OWNER_PID'])delete env[k];
 env.AI_TAB=env.AIAGENTS_INSTANCE;
}
const shellArgs=smoke?['-NoProfile','-NonInteractive','-Command',"Write-Output 'AIHOST_SMOKE'; [Console]::Write([char]27+'[2J'+[char]27+'[H'+'SCREEN_OK'); exit 0"]:
 ['-NoProfile','-NoLogo','-NoExit','-File',path.join(__dirname,'aipwsh-init.ps1'),'-NoPanel',...args];
const child=relay?pty.spawn(relaySpec[0],relaySpec.slice(1),{name:'xterm-256color',cols:termWidth(),rows:geometry.shell,cwd:process.cwd(),env,useConpty:true,useConptyDll:true,conptyInheritCursor:false}):pty.spawn(pwsh,shellArgs,{name:'xterm-256color',cols:termWidth(),rows:geometry.shell,cwd:process.cwd(),env,useConpty:true,useConptyDll:true,conptyInheritCursor:false});
const identity=path.join(state,`${process.pid}.json`);
fs.writeFileSync(identity,JSON.stringify({HostPid:process.pid,ShellPid:child.pid,Started:new Date().toISOString()}));
// The display is a viewport, not a retention limit: scrolled-off rows are kept.
// Raw transcripts can capture secrets, so the on-disk copies (.vtlog, .history,
// .history.idx) are opt-in with AIAGENTS_TRANSCRIPT=1; otherwise history lives
// in memory only and is gone when the host exits.
const keepTranscript=process.env.AIAGENTS_TRANSCRIPT==='1';
const transcript=keepTranscript?fs.createWriteStream(path.join(state,`${process.pid}.vtlog`),{flags:'a'}):null;
const history=keepTranscript?new TerminalHistory(path.join(state,`${process.pid}.history`)):{
 rows:[],count:0,queue:Promise.resolve(),
 append(rows){for(const r of rows)this.rows.push(r);this.count=this.rows.length;return this.queue;},
 async page(start,amount){start=Math.max(0,Math.min(start,this.count));return this.rows.slice(start,start+Math.max(0,amount));}
};
let outputQueue=Promise.resolve(),historyStart=null,historyRows=[],historyRequest=0,outputEnded=false;
const feed=smoke||relay?null:spawn(pwsh,['-NoProfile','-NonInteractive','-File',path.join(__dirname,'footer-feed.ps1'),'-TabPid',String(child.pid)],{windowsHide:true,stdio:['pipe','pipe','pipe'],env:{...env,AIAGENTS_SILENT:'1'}});
const errors=fs.createWriteStream(path.join(state,`${process.pid}.stderr.log`),{flags:'a'});
for(const stream of [transcript,errors].filter(Boolean))stream.on('error',e=>{
 process.stderr.write(`AI PowerShell cannot preserve terminal output: ${e.message}\n`);
 try{child.kill();}catch{}process.exit(1);
});
if(feed){
 feed.stdin.on('error',e=>{feedBusy=false;if(!closed){frame={Error:`Footer input closed: ${e.message}`};requestRender();}});
 feed.stderr.pipe(errors,{end:false});
 readline.createInterface({input:feed.stdout}).on('line',async line=>{
  try{frame=await telemetry.update(JSON.parse(line));}catch(e){frame={Error:`Footer data error: ${e.message}`};}
  feedBusy=false;requestRender();
 });
 feed.on('error',e=>{frame={Error:`Footer unavailable: ${e.message}`};requestRender();});
 feed.on('exit',code=>{if(!closed){frame={Error:`Footer worker exited (${code}); see ${state}`};requestRender();}});
}
function refresh(){if(feed && !feedBusy && !closed && feed.stdin.writable){feedBusy=true;feed.stdin.write(JSON.stringify({Width:viewportWidth})+'\n');}}
// A full process snapshot is expensive on this machine. Five-second updates
// keep the live footer useful while reducing idle CPU from the old 2s sweep.
const timer=smoke?null:setInterval(refresh,5000);refresh();
function requestRender(){if(!pending && !closed){pending=true;setImmediate(()=>{pending=false;render();});}}
function render(){
 if(smoke)return;
 const footer=footerRows(frame,viewportWidth), next=layout(height,footer.length,expanded,hidden);
 if(next.shell!==geometry.shell || term.cols!==termWidth()){geometry=next;term.resize(termWidth(),next.shell);child.resize(termWidth(),next.shell);previous=[];}
 geometry=next;offset=Math.max(0,Math.min(offset,Math.max(0,footer.length-next.page)));
 const rows=historyStart===null?terminalRows(term,stamper):historyRows.slice(0,next.shell);
 while(rows.length<next.shell)rows.push('');
 if(next.footer){
  rows.push(`\x1b[90m${clean(` Agents & usage ${offset+1}-${Math.min(footer.length,offset+next.page)}/${footer.length} | wheel scrolls footer · Ctrl+Alt+F6 expands`).slice(0,viewportWidth)}\x1b[0m`);
  rows.push(...footer.slice(offset,offset+next.page));
 }
 let out='\x1b[?2026h\x1b[?25l\x1b[?7l';
 for(let y=0;y<height;y++)if(rows[y]!==previous[y])out+=`\x1b[${y+1};1H\x1b[2K${rows[y]||''}`;
 // One visible rail tracks the working history and the footer separately.
 const shellTotal=history.count+next.shell, shellAt=historyStart??history.count;
 for(let y=0;y<height;y++){
  const inFooter=y>=next.shell, area=inFooter?next.footer:next.shell;
  const pos=inFooter?y-next.shell:y, total=inFooter?footer.length+1:shellTotal;
  const at=inFooter?offset:shellAt;
  const thumb=total<=area || (area>0 && pos>=Math.floor(at*area/total) && pos<Math.ceil((at+area)*area/total));
  out+=`\x1b[${y+1};${cols}H\x1b[90m${thumb?'█':'│'}\x1b[0m`;
 }
 previous=rows;
 const b=term.buffer.active;
 let cursorX=b.cursorX;
 if(stamper){const l=b.getLine(b.viewportY+b.cursorY),bl=l&&detectBullet(l.translateToString(true));if(bl && cursorX>=bl.insertAt)cursorX+=STAMP_WIDTH;}
 out+=`\x1b[${Math.min(geometry.shell,b.cursorY+1)};${cursorX+1}H\x1b[0m`;
 out+=term.modes.applicationCursorKeysMode?'\x1b[?1h':'\x1b[?1l';
 const mouse=term.modes.mouseTrackingMode;
 out+='\x1b[?1000l\x1b[?1002l\x1b[?1003l';
 out+=`\x1b[?${mouse==='any'?1003:1002}h\x1b[?1006h`;
 out+=(cursorVisible && historyStart===null?'\x1b[?25h':'')+'\x1b[?2026l';
 if(!process.stdout.write(out)){child.pause();process.stdout.once('drain',()=>{if(!closed&&!outputEnded)child.resume();});}
}
term.onData(data=>child.write(data));
term.onTitleChange(title=>{if(!smoke)process.stdout.write(`\x1b]0;${clean(title)}\x07`);});
let output='';
child.onData(data=>{
 if(smoke)output+=data;
 child.pause();
 outputQueue=outputQueue.then(async()=>{
  if(transcript && !transcript.write(data))await new Promise(r=>transcript.once('drain',r));
  // A chunk can scroll no more lines than its character count. Reserve only
  // that chunk's possible history, archive it, then release it from memory.
  term.options.scrollback=data.length+term.rows;
  await new Promise(r=>term.write(data,r));
  const normal=term.buffer.normal;
  await history.append(bufferRows(normal,0,normal.baseY,term.cols,stamper));
  term.options.scrollback=0;
  requestRender();
 }).catch(e=>{errors.write(e.stack+'\n');frame={Error:`Terminal history error: ${e.message}`};requestRender();})
 .finally(()=>{if(!closed&&!outputEnded)child.resume();});
});
async function scrollHistory(direction){
 const request=++historyRequest;
 if(direction==='end'){historyStart=null;historyRows=[];requestRender();return;}
 const start=direction==='home'?0:Math.max(0,(historyStart??history.count)+(direction==='up'?-geometry.shell:geometry.shell));
 if(start>=history.count){historyStart=null;historyRows=[];requestRender();return;}
 const rows=await history.page(start,geometry.shell);
 if(request!==historyRequest || closed)return;
 historyStart=start;historyRows=rows;previous=[];requestRender();
}
async function scrollHistoryLines(lines){
 const request=++historyRequest;
 const at=historyStart??history.count;
 const start=Math.max(0,Math.min(history.count,at+lines));
 if(start>=history.count){historyStart=null;historyRows=[];requestRender();return;}
 historyStart=start;const rows=await history.page(start,geometry.shell);
 if(request!==historyRequest || closed)return;
 historyRows=rows;previous=[];requestRender();
}
let railDragging=false;
async function jumpRail(y){
 if(y>geometry.shell){
  const footer=footerRows(frame,viewportWidth);
  const max=Math.max(0,footer.length-geometry.page);
  offset=Math.round(max*(y-geometry.shell-1)/Math.max(1,geometry.footer-1));
  requestRender();return;
 }
 const max=history.count;
 const start=Math.max(0,Math.min(max,Math.round(max*(y-1)/Math.max(1,geometry.shell-1))));
 if(start>=max){historyStart=null;historyRows=[];requestRender();return;}
 historyStart=start;historyRows=await history.page(start,geometry.shell);previous=[];requestRender();
}
function input(event){
 if(event.type==='focus'){previous=[];requestRender();return;}
 if(event.type==='shortcut'){
  const name=event.name;
  if(relay && name.startsWith('footer-'))return;
  if(name==='footer-expand')expanded=!expanded;
  else if(name==='footer-hide')hidden=!hidden;
  else if(name==='footer-up')offset=Math.max(0,offset-geometry.page);
  else if(name==='footer-down')offset+=geometry.page;
  else {scrollHistory(name==='history-up'?'up':name==='history-down'?'down':name==='history-home'?'home':'end').catch(e=>errors.write(e.stack+'\n'));return;}
  requestRender();return;
 }
 if(event.type==='mouse'){
  const wheel=event.down && (event.button===64||event.button===65);
  if(event.x===cols && !wheel){
   if(event.down && (event.button===0 || (railDragging && event.button===32))){railDragging=true;jumpRail(event.y).catch(e=>errors.write(e.stack+'\n'));}
   else if(!event.down)railDragging=false;
   return;
  }
  if(event.y>geometry.shell){
   if(wheel){offset=Math.max(0,offset+(event.button===64?-3:3));requestRender();}
   return;
  }
  if(relay && !wheel && term.modes.mouseTrackingMode==='none')return; // the CLI never asked for mouse input
  if(wheel){
   if(relay?term.modes.mouseTrackingMode!=='none':term.buffer.active===term.buffer.alternate){child.write(event.data);return;}
   scrollHistoryLines(event.button===64?-3:3).catch(e=>errors.write(e.stack+'\n'));return;
  }
 }
 if(historyStart!==null)scrollHistory('end').catch(e=>errors.write(e.stack+'\n'));
 if(event.data && !outputEnded){
  let d=event.data;
  // Only a CLI that enabled bracketed paste understands the markers.
  if(relay && !term.modes.bracketedPasteMode)d=d.replace(/\x1b\[20[01]~/g,'');
  if(d)child.write(d);
 }
}
const inputParser=new TerminalInput(input);
let inputFlush=null;
function rawInput(data){
 inputParser.feed(data);
 if(inputFlush)clearTimeout(inputFlush);
 if(inputParser.pending && !inputParser.paste)inputFlush=setTimeout(()=>{inputParser.flush();inputFlush=null;},25);
}
if(!smoke){
 process.stdout.write('\x1b[?1049h\x1b[?2004h\x1b[?1004h\x1b[?1000h\x1b[?1006h');process.stdin.setRawMode(true);process.stdin.setEncoding('utf8');process.stdin.on('data',rawInput);process.stdin.resume();
 process.stdout.on('resize',()=>{cols=process.stdout.columns;height=process.stdout.rows;viewportWidth=Math.max(1,cols-1);previous=[];requestRender();refresh();});
 requestRender();
}
function cleanup(){
 if(closed)return;closed=true;if(timer)clearInterval(timer);
 if(inputFlush)clearTimeout(inputFlush);
 if(feed){feed.stdin.end();feed.kill();}
 try{child.kill();}catch{}
 transcript?.end();errors.end();try{fs.unlinkSync(identity);}catch{}
 if(!smoke){process.stdin.setRawMode(false);process.stdin.pause();process.stdout.write('\x1b[?1004l\x1b[?2004l\x1b[?1l\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?7h\x1b[?1049l\x1b[?25h\x1b[0m');}
 term.dispose();
}
// On exit the real console is restored first; then the session (stamped rows)
// is written to stdout so it lands in Windows Terminal's native scrollback.
async function dumpSession(){
 await outputQueue;await history.queue;
 const normal=term.buffer.normal;
 const tail=bufferRows(normal,normal.baseY,term.rows,term.cols,stamper);
 const blank=r=>!r.replace(/\x1b\[[0-9;]*m/g,'').trim();
 while(tail.length&&blank(tail[tail.length-1]))tail.pop();
 const all=[];
 for(let at=0;at<history.count;at+=500)all.push(...await history.page(at,500));
 all.push(...tail);
 return all;
}
const write=text=>new Promise(r=>process.stdout.write(text,()=>r()));
child.onExit(async({exitCode})=>{
 outputEnded=true;await outputQueue;
 let session=null;
 if(relay&&!smoke){try{session=await dumpSession();}catch(e){errors.write(e.stack+'\n');}}
 cleanup();
 if(session){
  for(let i=0;i<session.length;i+=200)await write(session.slice(i,i+200).join('\r\n')+'\r\n');
 }
 // node-pty's ConPTY reader thread can remain referenced after its EOF. Close
 // the native PTY first, flush our files, then end this host's own runtime.
 Promise.all([transcript,errors].filter(Boolean).map(s=>s.writableFinished?Promise.resolve():new Promise(r=>s.once('finish',r)))).then(()=>{
  if(smoke)process.stdout.write(JSON.stringify({exitCode,output,pid:child.pid})+'\n',()=>process.exit(exitCode));
  else process.exit(exitCode);
 });
});
for(const signal of ['SIGTERM','SIGINT','SIGHUP'])process.on(signal,()=>{child.kill();cleanup();});
process.on('exit',cleanup);
