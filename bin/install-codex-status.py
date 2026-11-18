"""Install the shell's data-only adapter in every codex home and trust it.

This is an explicit owner-authorized installer, never a startup watcher.
"""
import json, os, pathlib, re, shutil, subprocess, tomllib

NL = chr(10)
root = pathlib.Path(__file__).resolve().parent.parent
script = (root / 'statusline/codex.cjs').as_posix()
command = 'node "' + script + '"'   # quoted: the toolkit may live in a path with spaces
package = pathlib.Path(os.environ['APPDATA']) / 'npm/node_modules/@openai/codex/node_modules/@openai'
exe = next(package.glob('codex-win32-*/vendor/*/bin/codex.exe'), None) or shutil.which('codex.exe')
if not exe: raise SystemExit('codex.exe not found')
# Every codex home on this machine: ~/.codex and any ~/.codex-<account> beside it.
homes = sorted(p for p in pathlib.Path.home().glob('.codex*') if p.is_dir() and (p / 'hooks.json').exists())
for home in homes:
    hooks_path = home / 'hooks.json'
    original = hooks_path.read_text(encoding='utf-8-sig')
    hooks = json.loads(original)
    backup = home / 'hooks.json.before-shared-status'
    if not backup.exists(): backup.write_text(original, encoding='utf-8')
    for event in ('SessionStart', 'UserPromptSubmit', 'Stop', 'SubagentStart', 'SubagentStop', 'SessionEnd'):
        groups = hooks.setdefault('hooks', {}).setdefault(event, [])
        if not any(script in h.get('command', '') for g in groups for h in g.get('hooks', [])):
            groups.append({'hooks': [{'type': 'command', 'command': command, 'commandWindows': command}]})
    hooks_path.write_text(json.dumps(hooks, indent=2) + '\n', encoding='utf-8')
    env = os.environ.copy(); env['CODEX_HOME'] = str(home)
    requests = [
        {'id':1,'method':'initialize','params':{'clientInfo':{'name':'ai-powershell-installer','version':'1'},'capabilities':{'experimentalApi':True}}},
        {'method':'initialized'},
        {'id':2,'method':'hooks/list','params':{}}
    ]
    import queue, threading
    server = subprocess.Popen([str(exe), '-c', 'skills.bundled.enabled=false', 'app-server'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, encoding='utf-8', env=env, creationflags=subprocess.CREATE_NO_WINDOW)
    messages = queue.Queue(); errors = []
    def read_messages():
        for line in server.stdout: messages.put(json.loads(line))
    def read_errors():
        for line in server.stderr: errors.append(line)
    threading.Thread(target=read_messages, daemon=True).start()
    threading.Thread(target=read_errors, daemon=True).start()
    try:
        for request in requests:
            server.stdin.write(json.dumps(request)+'\n'); server.stdin.flush()
            if 'id' in request:
                while True:
                    response = messages.get(timeout=30)
                    if response.get('id') == request['id']: break
    finally:
        server.stdin.close()
        try: server.wait(timeout=10)
        except subprocess.TimeoutExpired: server.kill(); server.wait()
    if errors: raise RuntimeError(''.join(errors))
    if 'error' in response: raise RuntimeError(response['error'])
    config_path = home / 'config.toml'
    text = config_path.read_text(encoding='utf-8-sig')
    backup = home / 'config.toml.before-shared-status'
    if not backup.exists(): backup.write_text(text, encoding='utf-8')
    parsed = tomllib.loads(text)
    # Trust ONLY the hook this installer added (matched by its exact command). Any other
    # hook in hooks.json keeps whatever trust state Codex gave it.
    for group in response['result']['data']:
        for hook in group['hooks']:
            if hook.get('sourcePath') != str(hooks_path): continue
            if script not in (hook.get('command') or '') + ' ' + (hook.get('commandWindows') or ''): continue
            header = '[hooks.state.' + json.dumps(hook['key']) + ']'
            line = 'trusted_hash = ' + json.dumps(hook['currentHash'])
            at = text.find(header)
            if at < 0:
                text += NL + header + NL + line + NL
            else:
                m = re.compile(r'^trusted_hash\s*=.*$', re.M).search(text, at + len(header))
                nxt = text.find(NL + '[', at + len(header))
                if m and (nxt < 0 or m.start() < nxt): text = text[:m.start()] + line + text[m.end():]
                else: text = text[:at + len(header)] + NL + line + text[at + len(header):]
    tomllib.loads(text)
    config_path.write_text(text, encoding='utf-8')
    print(home.name, 'data adapter installed; current handler hashes trusted')
