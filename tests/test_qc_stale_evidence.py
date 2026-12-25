"""A reviewer cannot accept content that changed during its review."""
import hashlib,json,os,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]

@pytest.mark.parametrize('mutation',['none','unicode','source','rule','evidence','config'])
def test_acceptance_is_bound_to_reviewed_content(tmp_path,mutation):
    bin=tmp_path/'bin';bin.mkdir();shutil.copy2(ROOT/'bin/qc-tick.ps1',bin/'qc-tick.ps1')
    for helper in ('owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw'):
        shutil.copy2(Path(__file__).resolve().parents[1]/'bin'/helper, bin/helper)
    q=tmp_path/'queue';(q/'done').mkdir(parents=True)
    source=tmp_path/'source.txt';source.write_text('original source € café 漢字' if mutation=='unicode' else 'original source',encoding='utf-8')
    rule=tmp_path/'rule.md';rule.write_text('original rule')
    (q/'done'/'example.json').write_text(json.dumps({'id':'example','dir':str(tmp_path),'files':['source.txt']}))
    cfg=tmp_path/'local'/'AIAgents';cfg.mkdir(parents=True)
    (cfg/'routing.json').write_text(json.dumps({'qc':{'to':['stub'],'model':'fixture','effort':'low','rules':[str(rule)]},'leadOnly':'NEVER_MATCH'}))
    (bin/'queue.ps1').write_text('''param($Command,$Queue,$Id,[switch]$Full,$Note)
if($Command -eq 'pack'){Get-Content -Raw (Join-Path (Split-Path $Queue) 'source.txt')}else{Add-Content (Join-Path $Queue 'transitions.txt') $Command}
''')
    (bin/'piece.ps1').write_text('''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
Set-Content (Join-Path $Dir 'VERDICT.txt') "ACCEPT`nReviewed original content."
switch($env:FIXTURE_MUTATION){
 'source'{Set-Content $env:FIXTURE_SOURCE 'changed source'}
 'rule'{Set-Content $env:FIXTURE_RULE 'changed rule'}
 'evidence'{Add-Content (Join-Path $Dir 'EVIDENCE.md') 'tampered evidence'}
 'config'{Add-Content (Join-Path $env:LOCALAPPDATA 'AIAgents/routing.json') ' '}
}
Push-Location $Dir
try{Invoke-Expression $Check}finally{Pop-Location}
exit 0
''')
    p=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(bin/'qc-tick.ps1'),'-Queue',str(q)],env={**os.environ,'LOCALAPPDATA':str(cfg.parent),'FIXTURE_MUTATION':mutation,'FIXTURE_SOURCE':str(source),'FIXTURE_RULE':str(rule)},capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert p.returncode==0,p.stderr
    transition=q/'transitions.txt'
    if mutation in ('none','unicode'):
        assert transition.read_text().strip()=='accept'
        binding=json.loads((q/'qc'/'example'/'ACCEPTANCE.json').read_text(encoding='utf-8-sig'))
        assert binding['evidence_sha256'].lower()==hashlib.sha256((q/'qc'/'example'/'EVIDENCE.md').read_bytes()).hexdigest()
    else:
        assert not transition.exists(),'Changed evidence must remain in done for a new review'
        assert (q/'done'/'example.json').exists()
        assert not (q/'qc'/'example'/'ACCEPTANCE.json').exists()
