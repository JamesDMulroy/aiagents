'use strict';
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const {spawnSync} = require('node:child_process');

const sources = ['footer-viewport.cjs', 'terminal-input.cjs', 'session-telemetry.cjs'];
const suites = sources.map(file => 'tests/' + file.replace(/\.cjs$/, '.test.cjs'));
const root = path.resolve(__dirname, '..');
const fixture = fs.mkdtempSync(path.join(os.tmpdir(), 'aiagents-portable-unit-'));
try {
  for (const dir of ['.tmp', 'src', 'tests']) fs.mkdirSync(path.join(fixture, dir));
  for (const file of [...sources.map(file => 'src/' + file), ...suites]) {
    fs.copyFileSync(path.join(root, file), path.join(fixture, file));
  }
  const env = {...process.env};
  delete env.NODE_OPTIONS;
  delete env.NODE_PATH;
  const run = spawnSync(process.execPath, ['--test', ...suites], {
    cwd: fixture, stdio: 'inherit', env,
  });
  if (run.error) throw run.error;
  if (run.signal) console.error('Portable unit tests interrupted:', run.signal);
  process.exitCode = run.status ?? 1;
} finally {
  fs.rmSync(fixture, {recursive: true, force: true});
}
