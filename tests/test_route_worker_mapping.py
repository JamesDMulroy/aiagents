"""Execute the real routing function with isolated owner configuration."""
import json
import os
from pathlib import Path
import shutil
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[1]
PWSH = shutil.which('pwsh')
pytestmark = pytest.mark.skipif(not PWSH, reason='PowerShell required')

def route(tmp_path, *, out='', security=False, workers=None, ladder=None):
    state = tmp_path / 'state' / 'AIAgents'
    state.mkdir(parents=True)
    cfg = {'workers': workers if workers is not None else {'cheap':'worker-a','next':'worker-b'},
           'levels': {'2': {'ladder':['cheap:model-a','next:model-b'] if ladder is None else ladder,'effort':'medium'}},
           'securityNames':'auth', 'noSecurityWork':['worker-a']}
    (state/'routing.json').write_text(json.dumps(cfg))
    (state/'workers-out.txt').write_text(out)
    script = tmp_path/'probe.ps1'
    script.write_text("""param($Source,$Security)
$ErrorActionPreference='Stop'
$ast=[Management.Automation.Language.Parser]::ParseFile($Source,[ref]$null,[ref]$null)
$f=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Set-Route'},$true)
Invoke-Expression $f.Extent.Text
. (Join-Path (Split-Path $Source) 'placement.ps1')
$g=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-Placement'},$true)
Invoke-Expression $g.Extent.Text
$P=@{id='routing-probe';level=2;files=@($(if($Security -eq 'yes'){'auth.py'}else{'logic.py'}));to='original';model='original';step=0}
try { Set-Route $P; @{piece=$P;error=$null}|ConvertTo-Json -Depth 8 -Compress }
catch { @{piece=$P;error=$_.Exception.Message}|ConvertTo-Json -Depth 8 -Compress }
""", encoding='utf-8')
    env={**os.environ,'LOCALAPPDATA':str(state.parent),'AIAGENTS_MACHINES':''}
    p=subprocess.run([PWSH,'-NoProfile','-NonInteractive','-File',str(script),str(ROOT/'bin/queue.ps1'),'yes' if security else 'no'],env=env,capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert p.returncode==0,p.stderr
    return json.loads(p.stdout)

def test_alias_maps_worker_and_escalation(tmp_path):
    result=route(tmp_path)
    assert result['error'] is None
    assert result['piece']['to']=='worker-a'
    assert result['piece']['escalate']==['worker-b:model-b']

@pytest.mark.parametrize('out',['cheap','worker-a'])
def test_quota_exclusion_matches_alias_or_worker(tmp_path,out):
    result=route(tmp_path,out=out)
    assert result['piece']['to']=='worker-b'

def test_security_exclusion_matches_resolved_worker(tmp_path):
    result=route(tmp_path,security=True)
    assert result['piece']['to']=='worker-b'

def test_missing_mapping_fails_without_mutating_assignment(tmp_path):
    result=route(tmp_path,workers={'next':'worker-b'})
    assert result['error'], 'Invalid routing configuration must report an actionable error'
    assert result['piece']['to']=='original'

def test_all_workers_excluded_fails_without_using_old_assignment(tmp_path):
    result=route(tmp_path,out='worker-a\nworker-b')
    assert result['error'], 'An exhausted ladder must not use a stale assignment'
    assert result['piece']['to']=='original'

def test_unconfigured_ladder_preserves_explicit_assignment(tmp_path):
    result=route(tmp_path,ladder=[])
    assert result['error'] is None
    assert result['piece']['to']=='original'

def test_work_holds_invalid_routes_and_releases_claims(tmp_path):
    state=tmp_path/'state'/'AIAgents';state.mkdir(parents=True)
    (state/'routing.json').write_text(json.dumps({'workers':{},'levels':{'2':{'ladder':['missing:model'],'effort':'medium'}}}))
    brief=tmp_path/'brief.md';brief.write_text('Never launch a worker for this invalid route.')
    queue=tmp_path/'queue'
    imports=tmp_path/'pieces.jsonl'
    imports.write_text('\n'.join(json.dumps({'id':f'bad-{i}','itemId':'routing-test','dir':str(tmp_path),'files':['logic.py'],'briefFile':str(brief),'check':'exit 0','level':2,'lock':'shared'}) for i in range(2)))
    env={**os.environ,'LOCALAPPDATA':str(state.parent)}
    def invoke(*args):
        return subprocess.run([PWSH,'-NoProfile','-NonInteractive','-File',str(ROOT/'bin/queue.ps1'),*args],env=env,capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    p=invoke('import','-Queue',str(queue),'-From',str(imports));assert p.returncode==0,p.stderr
    p=invoke('work','-Queue',str(queue),'-Slot','route-test')
    assert p.returncode==0,p.stderr
    assert sorted(x.stem for x in (queue/'held').glob('*.json'))==['bad-0','bad-1']
    assert not list((queue/'running').glob('*.json'))
    assert not list((queue/'locks').glob('*.lock'))
    events=[json.loads(x) for x in (queue/'events.jsonl').read_text(encoding='utf-8-sig').splitlines()]
    assert not any(x['event']=='started' for x in events)

def test_completion_keeps_actual_route_if_config_changes_during_work(tmp_path):
    state=tmp_path/'state'/'AIAgents';state.mkdir(parents=True)
    config=state/'routing.json'
    config.write_text(json.dumps({'workers':{'first':'worker-a'},'levels':{'2':{'ladder':['first:model-a'],'effort':'medium'}},'qc':{'to':[]}}))
    brief=tmp_path/'brief.md';brief.write_text('Fixture gate only; no model launch.')
    gate=tmp_path/'gate.ps1'
    gate.write_text('''param($Dir,$Files,$BriefFile,$To,$Model,$Effort,$Check)
@{workers=@{};levels=@{'2'=@{ladder=@('missing:model')}};qc=@{to=@()}}|ConvertTo-Json -Depth 8|Set-Content (Join-Path $env:LOCALAPPDATA 'AIAgents/routing.json')
exit 0
''')
    q=tmp_path/'queue';imports=tmp_path/'pieces.jsonl'
    imports.write_text(json.dumps({'id':'changed-config','itemId':'routing-test','dir':str(tmp_path),'files':['logic.py'],'briefFile':str(brief),'check':'exit 0','level':2,'lock':'shared'}))
    env={**os.environ,'LOCALAPPDATA':str(state.parent)}
    def invoke(*args):
        return subprocess.run([PWSH,'-NoProfile','-NonInteractive','-File',str(ROOT/'bin/queue.ps1'),*args],env=env,capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    p=invoke('import','-Queue',str(q),'-From',str(imports));assert p.returncode==0,p.stderr
    p=invoke('work','-Queue',str(q),'-Slot','route-test','-Gate',str(gate))
    assert p.returncode==0,p.stderr
    done=json.loads((q/'done'/'changed-config.json').read_text(encoding='utf-8-sig'))
    assert done['history'][-1]['to']=='worker-a'
    assert done['history'][-1]['model']=='model-a'
    assert not list((q/'running').glob('*.json'))
    assert not list((q/'locks').glob('*.lock'))
