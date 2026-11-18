'use strict';

// Forward keyboard and mouse bytes without readline reinterpreting them.
const shortcuts = new Map([
  ['\x1b[5;2~','history-up'], ['\x1b[6;2~','history-down'],
  ['\x1b[1;7H','history-home'], ['\x1b[1;7F','history-end'],
  ['\x1b[5;7~','footer-up'], ['\x1b[6;7~','footer-down'],
  ['\x1b[17;7~','footer-expand'], ['\x1b[18;7~','footer-hide'],
]);
class TerminalInput {
  constructor(emit) { this.emit=emit; this.pending=''; this.paste=false; }
  feed(chunk) {
    this.pending+=chunk;
    while(this.pending.length) {
      if(this.paste){
        const end=this.pending.indexOf('\x1b[201~');
        if(end>=0){this.emit({type:'data',data:this.pending.slice(0,end+6)});this.pending=this.pending.slice(end+6);this.paste=false;continue;}
        const n=Math.max(0,this.pending.length-5);
        if(n){this.emit({type:'data',data:this.pending.slice(0,n)});this.pending=this.pending.slice(n);}
        return;
      }
      if(this.pending[0]!=='\x1b') {
        const next=this.pending.indexOf('\x1b');
        const n=next<0?this.pending.length:next;
        this.emit({type:'data',data:this.pending.slice(0,n)});
        this.pending=this.pending.slice(n);continue;
      }
      if(this.pending.length===1)return;
      if(this.pending[1]==='[') {
        const match=/^\x1b\[([0-9;?<>]*)([@-~])/.exec(this.pending);
        if(!match)return;
        const sequence=match[0];this.pending=this.pending.slice(sequence.length);
        if(sequence==='\x1b[200~'){this.paste=true;this.emit({type:'data',data:sequence});}
        else if(shortcuts.has(sequence))this.emit({type:'shortcut',name:shortcuts.get(sequence)});
        else if(sequence==='\x1b[I'||sequence==='\x1b[O')this.emit({type:'focus'});
        else {
          const mouse=/^\x1b\[<(\d+);(\d+);(\d+)([Mm])$/.exec(sequence);
          if(mouse)this.emit({type:'mouse',data:sequence,button:Number(mouse[1]),x:Number(mouse[2]),y:Number(mouse[3]),down:mouse[4]==='M'});
          else this.emit({type:'data',data:sequence});
        }
        continue;
      }
      if(this.pending[1]==='O' && this.pending.length<3)return;
      const n=this.pending[1]==='O'?3:2;
      this.emit({type:'data',data:this.pending.slice(0,n)});
      this.pending=this.pending.slice(n);
    }
  }
  flush() { if(this.pending){this.emit({type:'data',data:this.pending});this.pending='';} }
}
module.exports={TerminalInput};
