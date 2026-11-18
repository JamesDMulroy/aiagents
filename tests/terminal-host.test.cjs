'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {Terminal}=require('@xterm/headless');
const {footerRows,layout,terminalRows}=require('../src/terminal-layout.cjs');
test('footer grows and shrinks with rows, preserves a working viewport',()=>{
 assert.equal(layout(60,3).footer,4);assert.equal(layout(60,15).footer,15);
 assert.equal(layout(60,100).footer,15);assert.equal(layout(60,100,true).footer,59);
 assert.equal(layout(60,100,false,true).shell,60);
});
test('every provider and every row remain available to page through',()=>{
 const names=['claude','codex','gemini','unregistered-ai'];
 const frame={Left:Array.from({length:1001},(_,i)=>[{t:names[i%4]+' '+i,c:'Green'}]),Right:[]};
 const rows=footerRows(frame,120);assert.equal(rows.length,1001);assert.match(rows[1000],/1000/);
});
test('narrow layouts retain all usage rows',()=>{
 assert.equal(footerRows({Left:[[{t:'agent'}]],Right:[[{t:'quota'}],[{t:'reset'}]]},50).length,4);
});
test('a common terminal width keeps agents left and usage right',()=>{
 const rows=footerRows({Left:[[{t:'agent'}]],Right:[[{t:'quota'}]]},100);
 assert.equal(rows.length,1);
 assert.ok(rows[0].indexOf('agent')<rows[0].indexOf('quota'));
});
test('a child clear-screen and alternate buffer cannot clear footer data',async()=>{
 const terminal=new Terminal({cols:30,rows:5,allowProposedApi:true});
 try{
  await new Promise(r=>terminal.write('\x1b[?1049h\x1b[2J\x1b[Hcodex input',r));
  const shell=terminalRows(terminal),footer=footerRows({Left:[[{t:'claude + codex agents'}]],Right:[]},30);
  assert.equal(shell.length,5);assert.match(shell[0],/codex input/);assert.match(footer[0],/claude \+ codex/);
 }finally{terminal.dispose();}
});
test('two terminal buffers cannot alter each other',async()=>{
 const a=new Terminal({cols:30,rows:5,allowProposedApi:true}),b=new Terminal({cols:30,rows:5,allowProposedApi:true});
 try{
  await new Promise(r=>a.write('FIRST',r));await new Promise(r=>b.write('\x1b[2JSECOND',r));
  assert.match(terminalRows(a)[0],/FIRST/);assert.match(terminalRows(b)[0],/SECOND/);
 }finally{a.dispose();b.dispose();}
});
