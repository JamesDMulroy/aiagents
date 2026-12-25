'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict');
const {Terminal}=require('@xterm/headless');
const {detectBullet,RowStamper,WIDTH}=require('../src/terminal-timestamps.cjs');
const {terminalRows}=require('../src/terminal-layout.cjs');
const strip=s=>s.replace(/\x1b\[[0-9;]*m/g,'');
const clockAt=(h,m,s)=>()=>new Date(2026,9,14,h,m,s);
async function screen(data,cols=60,rows=4){
 const t=new Terminal({cols,rows,allowProposedApi:true,scrollback:0});
 await new Promise(r=>t.write(data,r));return t;
}
test('bullet detection: Claude, Codex, and non-bullets',()=>{
 assert.equal(detectBullet('● hello').insertAt,2);
 assert.equal(detectBullet('  ⏺ hello').insertAt,4);
 assert.equal(detectBullet('• Reap done').rest,'Reap done');
 for(const s of ['· Thinking','✻ Churning','✢ x','* star','●nospace','● ','●','text ● x','- item',''])assert.equal(detectBullet(s),null,s);
});
test('stable time across repaints; new lines get their own time; LRU bounded; ttl',()=>{
 let t=new Date(2026,9,14,1,52,13);
 const s=new RowStamper({now:()=>t,max:3,ttl:600000});
 assert.equal(s.stamp('Reap and zombie changes'),'01:52:13');
 t=new Date(2026,9,14,1,52,20);
 assert.equal(s.stamp('Reap and zombie changes'),'01:52:13');
 assert.equal(s.stamp('Another line'),'01:52:20');
 for(const k of ['a','b','c','d'])s.stamp(k);
 assert.ok(s.map.size<=3);
 t=new Date(2026,9,14,2,0,0);
 assert.equal(s.stamp('Another line'),'02:00:00'); // evicted/expired -> fresh
});
test('streaming growth keeps the same time (prefix key)',()=>{
 let t=new Date(2026,9,14,1,0,0);const s=new RowStamper({now:()=>t});
 const a=s.stamp('Reap and zombie changes are in');t=new Date(2026,9,14,1,0,9);
 assert.equal(s.stamp('Reap and zombie changes are in. Next I will run'),a);
});
test('lines that only start alike keep their own times',()=>{
 let t=new Date(2026,9,14,1,0,0);const s=new RowStamper({now:()=>t});
 assert.equal(s.stamp('Bash(cd /c/Proj/AIAgents; git status)'),'01:00:00');
 t=new Date(2026,9,14,1,3,0);
 assert.equal(s.stamp('Bash(cd /c/Proj/AIAgents; git log -1)'),'01:03:00');
 // a long-finished shorter line is not mistaken for streaming growth
 t=new Date(2026,9,14,1,9,0);
 assert.equal(s.stamp('Bash(cd /c/Proj/AIAgents; git status) && more'),'01:09:00');
});
test('rendered row: stamp after bullet, ANSI + columns preserved, width accounted',async()=>{
 const t=await screen('\x1b[32m●\x1b[0m \x1b[1mbold\x1b[0m text\r\n· spinner\r\n• codex line');
 let now=new Date(2026,9,14,1,52,13);
 const st=new RowStamper({now:()=>now});
 const rows=terminalRows(t,st);
 assert.equal(strip(rows[0]).trimEnd(),'● 01:52:13 bold text');
 assert.equal(strip(rows[2]).trimEnd(),'• 01:52:13 codex line');
 assert.equal(strip(rows[1]).trimEnd(),'· spinner');
 assert.equal(strip(rows[0]).length,60+WIDTH);
 assert.match(rows[0],/\x1b\[0;38;5;2m●/);          // bullet colour kept
 assert.match(rows[0],/\x1b\[0;90m01:52:13 /); // dim gray stamp
 assert.match(rows[0],/\x1b\[0;1m.*bold/);      // bold kept after stamp
 // repaint at a later time keeps the first-seen time
 now=new Date(2026,9,14,1,59,59);
 assert.equal(strip(terminalRows(t,st)[0]).trimEnd(),'● 01:52:13 bold text');
 // without a stamper output is untouched
 assert.equal(strip(terminalRows(t)[0]).trimEnd(),'● bold text');
 t.dispose();
});
test('narrower terminal leaves room: long bullet row is not truncated',async()=>{
 const text='x'.repeat(49),t=await screen('● '+text,60-WIDTH);
 const row=strip(terminalRows(t,new RowStamper({now:clockAt(1,2,3)}))[0]);
 assert.equal(row.trimEnd(),'● 01:02:03 '+text);assert.equal(row.length,60);
 t.dispose();
});

test('a streaming row only inherits from a prefix still within TTL',()=>{
 let time=new Date(2026, 0, 1, 1),s=new RowStamper({now:()=>time,ttl:1000,growWindow:15000});
 assert.equal(s.stamp('first'),'01:00:00');
 time=new Date(2026, 0, 1, 1, 0, 0, 500);
 assert.equal(s.stamp('first grows'),'01:00:00');
 time=new Date(2026, 0, 1, 1, 0, 4);
 assert.equal(s.stamp('first grows again'),'01:00:04');
});
