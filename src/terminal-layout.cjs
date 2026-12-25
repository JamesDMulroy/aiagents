'use strict';
const {detectBullet}=require('./terminal-timestamps.cjs');
const colors = {Black:30,DarkRed:31,DarkGreen:32,DarkYellow:33,DarkBlue:34,DarkMagenta:35,DarkCyan:36,Gray:37,DarkGray:90,Red:91,Green:92,Yellow:93,Blue:94,Magenta:95,Cyan:96,White:97};
const clean = text => String(text ?? '').replace(/[\x00-\x1f\x7f-\x9f]/g, '');
const segmenter = new Intl.Segmenter(undefined, {granularity:'grapheme'});
function clusterWidth(cluster) {
  if (/^[\p{Mark}\p{Cf}]+$/u.test(cluster)) return 0;
  if (/\p{Emoji_Presentation}|\p{Regional_Indicator}|\uFE0F|\u20E3/u.test(cluster)) return 2;
  const n = cluster.codePointAt(0);
  return n >= 0x1100 && (n <= 0x115f || n === 0x2329 || n === 0x232a ||
    (n >= 0x2e80 && n <= 0xa4cf && n !== 0x303f) || (n >= 0xac00 && n <= 0xd7a3) ||
    (n >= 0xf900 && n <= 0xfaff) || (n >= 0xfe10 && n <= 0xfe19) ||
    (n >= 0xfe30 && n <= 0xfe6f) || (n >= 0xff01 && n <= 0xff60) ||
    (n >= 0xffe0 && n <= 0xffe6) || (n >= 0x1b000 && n <= 0x1b2ff) ||
    (n >= 0x20000 && n <= 0x3fffd)) ? 2 : 1;
}
function cell(segments, width) {
  let out='', used=0;
  outer: for (const s of segments || []) {
    out += `\x1b[${colors[s.c] || 37}m`;
    for (const {segment} of segmenter.segment(clean(s.t))) {
      const size = clusterWidth(segment);
      if (used + size > width) break outer;
      if (size || used) out += segment;
      used += size;
    }
  }
  return out+' '.repeat(Math.max(0,width-used))+'\x1b[0m';
}
function footerRows(frame, cols) {
  if (!frame) return [cell([{t:' Loading agents and usage…',c:'DarkGray'}],cols)];
  if (frame.Error) return [cell([{t:frame.Error,c:'Red'}],cols)];
  const left=frame.Left || [],right=frame.Right || [], rows=[];
  if (cols>=100 && right.length) {
    const rw=42, lw=cols-rw-3;
    for(let i=0;i<Math.max(left.length,right.length);i++) rows.push(cell(left[i],lw)+' | '+cell(right[i],rw));
  } else {
    for(const row of left) rows.push(cell(row,cols));
    if(right.length) rows.push('');
    for(const row of right) rows.push(cell(row,cols));
  }
  return rows;
}
function layout(height, desired, expanded=false, hidden=false) {
  // Keep the working pane dominant. Paging retains every footer row.
  const available=Math.max(0,height-1);
  const footer=hidden ? 0 : Math.min(desired+1,available,expanded ? available : Math.max(3,Math.floor(height/4)));
  return {footer, shell:Math.max(1,height-footer), page:Math.max(0,footer-1)};
}
function style(c) {
  let s=[0];
  for(const [fn,code] of [['isBold',1],['isDim',2],['isItalic',3],['isUnderline',4],['isBlink',5],['isInverse',7],['isInvisible',8],['isStrikethrough',9]]) if(c[fn]())s.push(code);
  for(const [side,base] of [['Fg',38],['Bg',48]]) {
    const value=c['get'+side+'Color']();
    if(c['is'+side+'RGB']())s.push(base,2,(value>>16)&255,(value>>8)&255,value&255);
    else if(c['is'+side+'Palette']())s.push(base,5,value);
  }
  return `\x1b[${s.join(';')}m`;
}
function bufferRows(buffer,start,count,cols,stamper) {
  const rows=[];
  for(let y=0;y<count;y++) {
    const line=buffer.getLine(start+y);let out='',last='';
    const bullet=stamper&&line?detectBullet(line.translateToString(true)):null;
    for(let x=0;x<cols;x++) {
      const c=line?.getCell(x);if(!c || c.getWidth()===0)continue;
      const attr=style(c);if(attr!==last){out+=attr;last=attr;}
      out+=c.getChars() || ' ';
      if(bullet && x===bullet.insertAt-1){out+=`[0;90m${stamper.stamp(bullet.rest)} `;last='';}
    }
    rows.push(out+'\x1b[0m');
  }
  return rows;
}
function terminalRows(term,stamper){return bufferRows(term.buffer.active,term.buffer.active.viewportY,term.rows,term.cols,stamper);}
module.exports={cell,footerRows,layout,terminalRows,bufferRows,clean};
