'use strict';
// A native Terminal pane with its own top-anchored, wheel-scrollable viewport.
// The command pane remains ordinary PowerShell; this process only owns the footer.
const fs = require('node:fs');
const path = require('node:path');
const readline = require('node:readline');
const {spawn} = require('node:child_process');
const {footerRows, clean} = require('../src/terminal-layout.cjs');
const {TerminalInput} = require('../src/terminal-input.cjs');
const {page, rail, safeWidth} = require('../src/footer-viewport.cjs');

const smoke = process.argv.includes('--smoke');
const i = process.argv.findIndex(x => x === '--tab-pid' || x === '--tab-token');
if ((!smoke && (i < 0 || !process.argv[i + 1])) || !process.stdin.isTTY || !process.stdout.isTTY)
  throw Error('The AI footer requires a Terminal pane and a tab identity.');
const root = path.resolve(__dirname, '..');
function resolvePwsh() {
  const configured = process.env.AIAGENTS_PWSH, fallback = path.join(process.env.ProgramFiles || '', 'PowerShell', '7', 'pwsh.exe');
  return configured && fs.existsSync(configured) ? configured : fs.existsSync(fallback) ? fallback : 'pwsh.exe';
}
const pwsh = resolvePwsh();
const feed = smoke ? null : spawn(pwsh, ['-NoProfile', '-NonInteractive', '-File', path.join(__dirname, 'footer-feed.ps1'),
  i >= 0 && process.argv[i] === '--tab-pid' ? '-TabPid' : '-TabToken', process.argv[i + 1]],
  {cwd: root, windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'], env: {...process.env, AIAGENTS_SILENT: '1'}});
const logDir = path.join(process.env.LOCALAPPDATA || root, 'AIAgents');
fs.mkdirSync(logDir, {recursive: true});
const errors = smoke ? null : fs.createWriteStream(path.join(logDir, 'footer-errors.log'), {flags: 'a'});
if (feed) feed.stderr.pipe(errors, {end: false});
let frame = smoke ? {Left: Array.from({length: 30}, (_, n) => [{t: `row ${n}`, c: 'White'}]), Right: []} : null;
let offset = 0, width = safeWidth(process.stdout.columns);
let height = process.stdout.rows, busy = false, closed = false, pending = false;

function render() {
  if (closed) return;
  if (!width) {
    process.stdout.write('\x1b[?25l\x1b[H\x1b[J');
    return;
  }
  const rows = footerRows(frame, width);
  const view = page(rows, height, offset);
  offset = view.at;
  const thumb = rail(offset, rows.length, view.body);
  let out = '\x1b[?2026h\x1b[?25l';
  const label = ` Agents & usage ${rows.length ? offset + 1 : 0}-${Math.min(rows.length, offset + view.body)}/${rows.length}  |  wheel scrolls`;
  out += `\x1b[1;1H\x1b[2K\x1b[90m${clean(label).slice(0, width)}\x1b[0m`;
  for (let y = 0; y < view.body; y++) {
    out += `\x1b[${y + 2};1H\x1b[2K${view.rows[y] || ''}`;
  }
  for (let y = 0; y < height; y++)
    out += `\x1b[${y + 1};${width + 1}H\x1b[90m${thumb(y) ? '█' : '│'}\x1b[0m`;
  process.stdout.write(out + '\x1b[1;1H\x1b[?2026l');
}
function requestRender() {
  if (!pending && !closed) {
    pending = true;
    setImmediate(() => { pending = false; render(); });
  }
}
function refresh() {
  if (feed && !busy && !closed && feed.stdin.writable) {
    busy = true;
    feed.stdin.write(JSON.stringify({Width: width}) + '\n');
  }
}
if (feed) {
  readline.createInterface({input: feed.stdout}).on('line', line => {
    try { frame = JSON.parse(line); } catch (e) { frame = {Error: `Footer data error: ${e.message}`}; }
    busy = false;
    requestRender();
  });
  feed.on('error', e => { frame = {Error: `Footer worker failed: ${e.message}`}; requestRender(); });
  feed.on('exit', code => {
    if (code === 0) { cleanup(); process.exit(0); }
    else { frame = {Error: `Footer worker exited (${code}); see ${path.join(logDir, 'footer-errors.log')}`}; requestRender(); }
  });
}
let inputFlush = null;
function input(event) {
  const count = footerRows(frame, width).length;
  const visible = Math.max(0, height - 1);
  const max = Math.max(0, count - visible);
  if (event.type === 'mouse') {
    if (event.down && (event.button === 64 || event.button === 65))
      offset += event.button === 64 ? -3 : 3;
    else if (width && event.down && event.x >= width + 1)
      offset = Math.round(max * Math.max(0, event.y - 2) / Math.max(1, height - 2));
  } else if (event.type === 'data') {
    if (event.data === '\x1b[5~') offset -= visible;
    else if (event.data === '\x1b[6~') offset += visible;
    else if (event.data === '\x1b[H' || event.data === '\x1b[1~') offset = 0;
    else if (event.data === '\x1b[F' || event.data === '\x1b[4~') offset = max;
    else if (event.data === '\x1b[A') offset--;
    else if (event.data === '\x1b[B') offset++;
  }
  offset = Math.max(0, Math.min(max, offset));
  requestRender();
}
const parser = new TerminalInput(input);
function rawInput(data) {
  parser.feed(data);
  if (inputFlush) clearTimeout(inputFlush);
  if (parser.pending && !parser.paste) inputFlush = setTimeout(() => { parser.flush(); inputFlush = null; }, 25);
}
function cleanup() {
  if (closed) return;
  closed = true;
  if (timer) clearInterval(timer);
  if (inputFlush) clearTimeout(inputFlush);
  if (feed) { feed.stdin.end(); if (feed.exitCode === null) feed.kill(); }
  if (errors) errors.end();
  if (process.stdin.isTTY) { process.stdin.setRawMode(false); process.stdin.pause(); }
  process.stdout.write('\x1b[?1000l\x1b[?1006l\x1b[?25h\x1b[?1049l');
}
process.stdin.setRawMode(true);
process.stdin.setEncoding('utf8');
process.stdin.on('data', rawInput);
process.stdin.resume();
process.stdout.on('resize', () => {
  width = safeWidth(process.stdout.columns);
  height = process.stdout.rows;
  requestRender();
  refresh();
});
process.stdout.write('\x1b[?1049h\x1b[?1000h\x1b[?1006h');
process.on('SIGINT', () => { cleanup(); process.exit(0); });
process.on('SIGTERM', () => { cleanup(); process.exit(0); });
process.on('exit', cleanup);
const timer = smoke ? null : setInterval(refresh, 15000);
refresh();
requestRender();
