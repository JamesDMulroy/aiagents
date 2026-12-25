'use strict';
const {test}=require('node:test'),assert=require('node:assert/strict');
const {cell,footerRows}=require('../src/terminal-layout.cjs');
const strip=s=>s.replace(/\x1b\[[\d;]*m/g,'');
test('footer clips and pads in display columns without splitting graphemes',()=>{
 assert.equal(strip(cell([{t:'界'},{t:'x'}],2)),'界');
 assert.equal(strip(cell([{t:'e\u0301x'}],1)),'e\u0301');
 assert.equal(strip(cell([{t:'👩‍💻x'}],2)),'👩‍💻');
 assert.equal(strip(cell([{t:'界x'}],1)),' ');
 assert.equal(strip(cell([{t:'abc'}],4)),'abc ');
 assert.ok(cell([{t:'x'}],1).endsWith('\x1b[0m'));
 assert.equal(strip(footerRows(null,2)[0]),' L');
});
