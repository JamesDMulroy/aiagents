"""Real QC orchestration with deterministic local gate and queue doubles."""
import json,os,shutil,subprocess
from pathlib import Path
import pytest
SOURCE=Path(__file__).resolve().parents[1]/'bin/qc-tick.ps1'

@pytest.mark.parametrize('kind',['complete','missing','empty','relative'])
def test_rules_are_complete_and_required_before_review(tmp_path,kind):
    bin=tmp_path/'bin';bin.mkdir();shutil.copy2(SOURCE,bin/'qc-tick.ps1')
    for helper in ('owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw'):
        shutil.copy2(Path(__file__).resolve().parents[1]/'bin'/helper, bin/helper)
    q=tmp_path/'queue';(q/'done').mkdir(parents=True)
    (q/'done'/'example.json').write_text(json.dumps({'id':'example','dir':str(tmp_path),'files':['result.py']}))
    rule=tmp_path/'rules with spaces.md'
    content='RULE_START\n'+('All evidence must be preserved.\n'*500)+'RULE_END\n'
    if kind in ('complete','relative'):rule.write_text(content)
    cfg=tmp_path/'local'/'AIAgents';cfg.mkdir(parents=True)
    (cfg/'routing.json').write_text(json.dumps({'qc':{'to':['stub'],'model':'test','effort':'low','rules':[] if kind=='empty' else [os.path.relpath(rule,cfg) if kind=='relative' else str(rule)]},'leadOnly':'NEVER_MATCH'}))
    (bin/'queue.ps1').write_text('''param($Command,$Queue,$Id,[switch]$Full,$Note)
if($Command -eq 'pack'){'COMPLETE_SOURCE_EVIDENCE'}else{Add-Content (Join-Path $Queue 'transitions.txt') $Command}
''')
    (bin/'piece.ps1').write_text('''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
Set-Content (Join-Path $Dir 'CALLED') 'yes'
Copy-Item $BriefFile (Join-Path $Dir 'received-brief.txt')
Set-Content (Join-Path $Dir 'VERDICT.txt') "REJECT`nThe configured rule requires changes."
Push-Location $Dir
try{Invoke-Expression $Check}finally{Pop-Location}
exit 0
''')
    p=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(bin/'qc-tick.ps1'),'-Queue',str(q)],env={**os.environ,'LOCALAPPDATA':str(cfg.parent)},capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    work=q/'qc'/'example';transition=q/'transitions.txt'
    if kind=='missing':
        assert not (work/'CALLED').exists(),'Missing configured rule must prevent reviewer launch'
        assert not transition.exists(),'Incomplete rule evidence cannot transition production'
        assert (q/'done'/'example.json').exists()
        assert 'rule' in (p.stdout+p.stderr).lower()
    else:
        assert p.returncode==0,p.stderr
        assert (work/'CALLED').exists()
        if kind in ('complete','relative'):
            evidence=(work/'EVIDENCE.md').read_text(encoding='utf-8-sig')
            assert content in evidence,'Configured rule must be copied in full, not previewed'
            assert str(rule) in evidence,'Rule provenance must be retained'
        assert transition.read_text().strip()=='reject'
