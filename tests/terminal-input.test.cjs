'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict');
const {TerminalInput}=require('../src/terminal-input.cjs');
test('Backspace and pasted text pass through exactly once',()=>{
 const events=[],input=new TerminalInput(x=>events.push(x));
 input.feed('word\x7f');input.feed('\x08');
 assert.deepEqual(events,[{type:'data',data:'word\x7f'},{type:'data',data:'\x08'}]);
});
test('split mouse wheel and ordinary CSI are preserved',()=>{
 const events=[],input=new TerminalInput(x=>events.push(x));
 input.feed('\x1b[<64;12;');input.feed('9M\x1b[A');
 assert.deepEqual(events,[
  {type:'mouse',data:'\x1b[<64;12;9M',button:64,x:12,y:9,down:true},
  {type:'data',data:'\x1b[A'},
 ]);
});
test('footer and history shortcuts do not reach the child',()=>{
 const events=[],input=new TerminalInput(x=>events.push(x));
 input.feed('\x1b[5;2~\x1b[6;7~x');
 assert.deepEqual(events,[
  {type:'shortcut',name:'history-up'},
  {type:'shortcut',name:'footer-down'},
  {type:'data',data:'x'},
 ]);
});
test('bracketed paste cannot trigger host shortcuts',()=>{
 const events=[],input=new TerminalInput(x=>events.push(x));
 input.feed('\x1b[200~text\x1b[5;');input.feed('2~\x1b[201~');
 assert.equal(events.filter(x=>x.type==='shortcut').length,0);
 assert.equal(events.filter(x=>x.type==='data').map(x=>x.data).join(''),'\x1b[200~text\x1b[5;2~\x1b[201~');
});

test('split CSI subparameters end before a following fixed shortcut',()=>{
 const events=[],input=new TerminalInput(x=>events.push(x));
 input.feed('\x1b[97:');assert.deepEqual(events,[]);
 input.feed('65;5u\x1b[5;2~');
 assert.deepEqual(events,[{type:'data',data:'\x1b[97:65;5u'},{type:'shortcut',name:'history-up'}]);
});
