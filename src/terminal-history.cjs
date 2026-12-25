'use strict';
const fs=require('node:fs');
// Disk-backed scrollback: only the requested viewport is read into memory.
// The separate fixed-width index avoids scanning or retaining the whole log.
class TerminalHistory {
 constructor(file){this.file=file;fs.writeFileSync(file,'');fs.writeFileSync(file+'.idx','');this.count=0;this.bytes=0;this.queue=Promise.resolve();}
 append(rows){
  if(!rows.length)return this.queue;
  const write=this.queue.then(async()=>{
   if(this.rollbackError)throw this.rollbackError;
   const data=Buffer.from(rows.map(r=>JSON.stringify(r)+'\n').join(''));
   const index=Buffer.alloc(rows.length*8);let pos=this.bytes;
   for(let i=0;i<rows.length;i++){index.writeBigUInt64LE(BigInt(pos),i*8);pos+=Buffer.byteLength(JSON.stringify(rows[i])+'\n');}
   try {
    await fs.promises.appendFile(this.file,data);
    await fs.promises.appendFile(this.file+'.idx',index);
   } catch (error) {
    const reset=await Promise.allSettled([
     fs.promises.truncate(this.file,this.bytes),
     fs.promises.truncate(this.file+'.idx',this.count*8),
    ]);
    if(reset.some(x=>x.status==='rejected')){
     this.rollbackError=new AggregateError(
      [error,...reset.filter(x=>x.status==='rejected').map(x=>x.reason)],
      'Could not restore the terminal history after append failure');
     throw this.rollbackError;
    }
    throw error;
   }
   this.bytes=pos;this.count+=rows.length;
  });
  this.queue=write.catch(()=>{});
  return write;
 }
 async page(start,amount){
  await this.queue;
  start=Math.max(0,Math.min(start,this.count));amount=Math.min(amount,this.count-start);
  if(amount<=0)return [];
  const idx=await fs.promises.open(this.file+'.idx','r'),data=await fs.promises.open(this.file,'r');
  try{
   const entries=Buffer.alloc((amount+(start+amount<this.count?1:0))*8);
   await idx.read(entries,0,entries.length,start*8);
   const first=Number(entries.readBigUInt64LE()),last=start+amount<this.count?Number(entries.readBigUInt64LE(amount*8)):this.bytes;
   const bytes=Buffer.alloc(last-first);await data.read(bytes,0,bytes.length,first);
   return bytes.toString('utf8').trimEnd().split('\n').map(s=>JSON.parse(s));
  }finally{await idx.close();await data.close();}
 }
}
module.exports={TerminalHistory};
