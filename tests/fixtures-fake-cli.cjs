'use strict';
// Stand-in for an AI CLI: Claude-like bullets, one line of input, exit code 7.
const args=process.argv.slice(2);
if(process.env.FAKE_MODE==='probe'){
 process.stdout.write('PROBE '+process.env.AIAGENTS_RELAY_ACTIVE+' '+process.stdout.columns+'x'+process.stdout.rows+'\r\nREADY> ');
 process.stdin.setRawMode&&process.stdin.setRawMode(true);process.stdin.once('data',()=>process.exit(0));
}else if(process.env.FAKE_MODE==='ctrlc'){
 process.stdout.write('READY> ');
 process.stdin.setRawMode&&process.stdin.setRawMode(true);process.stdin.on('data',d=>{if(d.includes(3))process.exit(42);});
}else{
process.stdout.write('\x1b[32m\u25cf\x1b[0m hello from the fake cli\r\n');
process.stdout.write('\u2022 codex style bullet\r\n');
process.stdout.write('ARGS='+JSON.stringify(args)+'\r\n');
process.stdout.write('\u00b7 spinner row is not a bullet\r\n');
process.stdout.write('READY> ');
process.stdin.setRawMode&&process.stdin.setRawMode(true);
process.stdin.setEncoding('utf8');
let buf='';
process.stdin.on('data',d=>{
 buf+=d;
 const i=buf.search(/[\r\n]/);
 if(i<0)return;
 process.stdout.write('\r\n\u25cf you typed: '+buf.slice(0,i)+'\r\n');
 setTimeout(()=>process.exit(Number(process.env.FAKE_EXIT||7)),50);
});
}
