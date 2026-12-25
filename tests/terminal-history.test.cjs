'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {Terminal}=require('@xterm/headless');
const {TerminalHistory}=require('../src/terminal-history.cjs');
const {bufferRows}=require('../src/terminal-layout.cjs');
test('disk scrollback preserves all scrolled rows across chunks and reads only requested pages',async()=>{
 const dir=fs.mkdtempSync(path.join(__dirname,'..','.tmp','history-'));
 const terminal=new Terminal({cols:80,rows:5,allowProposedApi:true,scrollback:0});
 try{
  const history=new TerminalHistory(path.join(dir,'history'));
  for(let chunk=0;chunk<5;chunk++){
   const data=Array.from({length:20},(_,n)=>'line '+(chunk*20+n)+' 日本').join('\r\n')+'\r\n';
   terminal.options.scrollback=data.length+terminal.rows;
   await new Promise(r=>terminal.write(data,r));
   await history.append(bufferRows(terminal.buffer.normal,0,terminal.buffer.normal.baseY,terminal.cols));
   terminal.options.scrollback=0;
   assert.equal(terminal.buffer.normal.baseY,0);
  }
  assert.equal(history.count,96);
  assert.match((await history.page(0,1))[0],/line 0 日本/);
  assert.match((await history.page(95,100))[0],/line 95 日本/);
  assert.equal((await history.page(50,4)).length,4);
  assert.equal(fs.statSync(history.file+'.idx').size,history.count*8);
 }finally{terminal.dispose();fs.rmSync(dir,{recursive:true,force:true});}
});

test('partial index write is rolled back without hiding committed UTF-8 rows',async()=>{
 const dir=fs.mkdtempSync(path.join(require('node:os').tmpdir(),'history-'));
 const original=fs.promises.appendFile;
 try {
  const file=path.join(dir,'history'),h=new TerminalHistory(file);
  assert.deepEqual(await h.page(0,10),[]);
  await h.append(['日本']);
  fs.promises.appendFile=async(p,buf)=>{
   if(String(p).endsWith('.idx')){
    await original(p,buf.subarray(0,3));
    throw Error('fixture index write failed');
   }
   return original(p,buf);
  };
  await assert.rejects(h.append(['discard me']),/fixture index/);
  fs.promises.appendFile=original;
  assert.equal(h.count,1);
  assert.equal(fs.statSync(file+'.idx').size,8);
  assert.deepEqual(await h.page(0,2),['日本']);
  await h.append(['世界']);
  assert.deepEqual(await h.page(0,2),['日本','世界']);
 }finally{fs.promises.appendFile=original;fs.rmSync(dir,{recursive:true,force:true});}
});
