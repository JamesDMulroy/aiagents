'use strict';
// Automatic "first seen" timestamps for AI message bullets. Provider-neutral:
// Claude draws U+25CF / U+23FA, Codex draws U+2022. Spinner and status glyphs
// (middle dot, asterisk, star shapes) are deliberately not bullets.
const WIDTH=9; // "HH:MM:SS " columns added after "bullet + space"
const BULLET=/^( *)([●⏺•]) (?=\S)/u;
function detectBullet(text){
 const m=BULLET.exec(text||'');
 // insertAt = column just after "bullet + space"; rest = message text.
 return m?{insertAt:m[1].length+2,rest:text.slice(m[0].length)}:null;
}
const pad=n=>String(n).padStart(2,'0');
const clock=d=>`${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`;
// TUIs repaint, scroll and stream constantly, so a row has no stable identity.
// Key by the row's whole message text: it survives repaints and moves up the
// screen, and different lines that merely start alike (successive
// "● Bash(cd ..." tool rows) keep their own times. A row still streaming grows
// from a recently seen shorter version; it inherits that version's time.
// Entries are bounded (LRU) and expire when unseen for TTL ms so a later
// identical line gets a fresh time.
class RowStamper{
 constructor({now=()=>new Date(),max=4000,ttl=600000,growWindow=15000,recentMax=64}={}){
  this.now=now;this.max=max;this.ttl=ttl;this.growWindow=growWindow;this.recentMax=recentMax;
  this.map=new Map();this.recent=[];
 }
 stamp(rest){
  const key=rest.trimEnd(),t=this.now().getTime();
  let e=this.map.get(key);
  if(e && t-e.seen>this.ttl)e=null;
  if(!e){
   // streaming growth: newest first, a shorter prefix seen moments ago
   for(let i=this.recent.length-1;i>=0;i--){
    const k=this.recent[i],p=this.map.get(k);
    if(p && k.length>0 && k.length<key.length && key.startsWith(k) && t-p.seen<=Math.min(this.growWindow,this.ttl)){e={time:p.time};break;}
   }
   if(!e)e={time:clock(this.now())};
   this.recent.push(key);if(this.recent.length>this.recentMax)this.recent.shift();
  }
  e.seen=t;this.map.delete(key);this.map.set(key,e); // refresh LRU order
  while(this.map.size>this.max)this.map.delete(this.map.keys().next().value);
  return e.time;
 }
}
module.exports={WIDTH,detectBullet,RowStamper,clock};
