"""An explicit QC prerequisite cannot be satisfied by an unreviewed done record; covers: 0.P7."""
import json,os,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
@pytest.mark.parametrize('state,blocked,present',[('done',True,True),('accepted',False,True),('failed',True,True),('done',False,False)])
def test_after_accepted_requires_exact_accepted_state(tmp_path,state,blocked,present):
 script=tmp_path/'probe.ps1';script.write_text('''$ErrorActionPreference='Stop'
$t=$null;$e=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($env:QUEUE_SOURCE,[ref]$t,[ref]$e)
$f=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-Eligible'},$true);Invoke-Expression $f.Extent.Text
. (Join-Path (Split-Path $env:QUEUE_SOURCE) 'placement.ps1')
$g=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-Placement'},$true);Invoke-Expression $g.Extent.Text
function Find-State {param($id) $env:PREREQUISITE_STATE}
$Q=$PSScriptRoot
$piece=@{id='next'};if($env:HAS_PREREQUISITE -eq '1'){$piece.afterAccepted=@('prior')}
@{reason=(Test-Eligible $piece @())}|ConvertTo-Json -Compress
''')
 p=subprocess.run([shutil.which('pwsh.exe') or shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script)],capture_output=True,text=True,env=dict(os.environ,QUEUE_SOURCE=str(ROOT/'bin/queue.ps1'),PREREQUISITE_STATE=state,HAS_PREREQUISITE=str(int(present)),LOCALAPPDATA=str(tmp_path/'local'),AIAGENTS_MACHINES=''),creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert p.returncode==0,p.stderr
 reason=json.loads(p.stdout)['reason'];assert bool(reason)==blocked
 if blocked:assert 'prior' in reason

@pytest.mark.parametrize('dependency,valid',[('prior',True),('../bad',False),(None,True)])
def test_cli_admits_only_safe_accepted_prerequisite(tmp_path,dependency,valid):
 q=tmp_path/'queue';local=tmp_path/'local';local.mkdir()
 p=subprocess.run([shutil.which('pwsh.exe') or shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(ROOT/'bin/queue.ps1'),'add','-Queue',str(q),'-Id','sample','-ItemId','0.P7','-Run','echo fixture']+(['-AfterAccepted',dependency] if dependency is not None else []),capture_output=True,text=True,env=dict(os.environ,LOCALAPPDATA=str(local)),creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 if valid:
  assert p.returncode==0,p.stderr
  record=json.loads((q/'pending/sample.json').read_text(encoding='utf-8-sig'))
  if dependency is None:assert 'afterAccepted' not in record
  else:assert record['afterAccepted']==['prior']
 else:
  assert p.returncode!=0 and 'accepted prerequisite' in p.stderr.lower()
  assert not (q/'pending/sample.json').exists()
