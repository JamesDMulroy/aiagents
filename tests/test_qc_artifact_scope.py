"""Run the real QC orchestration against deterministic gate/queue substitutes."""
import json,os,shutil,subprocess
from pathlib import Path
import pytest
SOURCE=Path(__file__).resolve().parents[1]/'bin/qc-tick.ps1'

@pytest.mark.parametrize('gate_exit', [0,1])
def test_qc_contract_preserves_declared_artifact_scope(tmp_path,gate_exit):
    bin=tmp_path/'bin';bin.mkdir()
    shutil.copy2(SOURCE,bin/'qc-tick.ps1')
    for helper in ('owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw'):
        shutil.copy2(Path(__file__).resolve().parents[1]/'bin'/helper, bin/helper)
    q=tmp_path/'queue';(q/'done').mkdir(parents=True)
    (q/'done'/'example.json').write_text(json.dumps(dict(id='example',dir=str(tmp_path),files=['result.py'])),encoding='utf-8')
    cfg=tmp_path/'local'/'AIAgents';cfg.mkdir(parents=True)
    (cfg/'routing.json').write_text(json.dumps({'qc':{'to':['stub'],'model':'test','effort':'low'},'leadOnly':'NEVER_MATCH'}),encoding='utf-8')
    (bin/'queue.ps1').write_text('''param($Command,$Queue,$Id,$MaxChars,$DiffChars,[switch]$Full,$Note)
if($Command -eq 'pack'){if($Full){'FULL_EVIDENCE_START';('all evidence ' * 500);'FULL_EVIDENCE_END'}else{'INCOMPLETE_PREVIEW'}}
else {Add-Content (Join-Path $Queue 'transitions.txt') $Command}
''',encoding='utf-8')
    (bin/'piece.ps1').write_text('''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
$ErrorActionPreference='Stop'
Copy-Item -LiteralPath $BriefFile -Destination (Join-Path $Dir 'received-brief.txt')
Set-Content -LiteralPath (Join-Path $Dir 'VERDICT.txt') "ACCEPT`nevidence checked"
function pwsh { throw 'A check already runs inside PowerShell; no nested interpreter launch' }
Push-Location $Dir
try { Invoke-Expression $Check } finally { Pop-Location }
exit '''+str(gate_exit),encoding='utf-8')
    env=dict(os.environ,LOCALAPPDATA=str(tmp_path/'local'))
    r=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(bin/'qc-tick.ps1'),'-Queue',str(q),'-Id','example'],env=env,capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert r.returncode==0,r.stderr
    work=q/'qc'/'example'
    full=work/'EVIDENCE.md'
    assert full.exists(),'QC needs a durable complete evidence artifact'
    evidence=full.read_text(encoding='utf-8-sig')
    assert 'FULL_EVIDENCE_START' in evidence and 'FULL_EVIDENCE_END' in evidence
    brief=(work/'received-brief.txt').read_text(encoding='utf-8-sig')
    assert str(full) in brief
    assert 'never reject because it is truncated' not in brief
    assert 'do not open the project' not in brief
    assert 'one finished coding piece' not in brief
    assert 'declared artifact' in brief
    assert 'type EVIDENCE.md' in brief
    assert 'no workdir override' in brief
    assert 'with the quoted evidence path' not in brief
    assert 'do not demand implementation edits outside' in brief
    assert 'missing required implementation diff' in brief
    assert 'evidence of the requested read or review' in brief
    transition=(q/'transitions.txt').read_text() if (q/'transitions.txt').exists() else ''
    assert ('accept' in transition)==(gate_exit==0),'A verdict from a failed gate cannot accept production work'
