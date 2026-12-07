"""Queue producers and publication share one repository ownership seam."""
import json,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
@pytest.mark.parametrize('mode,expected_status,expected_calls,expected_releases', [('busy','busy',0,0),('available','invoked',1,1),('nongit','invoked',1,0),('throws','error',1,1)])
def test_repository_claim_lifecycle(tmp_path,mode,expected_status,expected_calls,expected_releases):
 script=tmp_path/'repository-claim.ps1';script.write_text(r'''
$ErrorActionPreference='Stop';$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($args[0],[ref]$tokens,[ref]$errors)
$definition=$ast.Find({param($node)$node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-QueueRepositoryClaim'},$true)
if(-not $definition){throw 'repository claim seam missing'};Invoke-Expression $definition.Extent.Text
$script:mode=$args[1];$script:calls=0;$script:releases=0
function Get-RepositoryLeasePath {param($Directory) if($script:mode -eq 'nongit'){return $null};return 'fixture.lock'}
function Enter-RepositoryLease {param($Path) if($script:mode -eq 'busy'){return $null};return @{owned=$true}}
function Exit-RepositoryLease {param($Lease) $script:releases++}
$piece=@{id='piece';dir='fixture';attempts=2;history=@('retained')}
try{$result=Invoke-QueueRepositoryClaim -Piece $piece -Slot 'slot-a' -Producer {param($producerPiece)$script:calls++;if($script:mode -eq 'throws'){throw 'producer defect'};return @{status='invoked';slot='slot-a';exitCode=0}}}catch{$result=@{status='error';message=$_.Exception.Message}}
@{result=$result;calls=$script:calls;releases=$script:releases;piece=$piece}|ConvertTo-Json -Depth 8 -Compress
''',encoding='utf-8')
 completed=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script),str(ROOT/'bin/queue.ps1'),mode],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert completed.returncode==0,(completed.stdout,completed.stderr)
 observed=json.loads(completed.stdout)
 assert observed['result']['status']==expected_status
 assert observed['calls']==expected_calls and observed['releases']==expected_releases
 assert observed['piece']['attempts']==2 and observed['piece']['history']==['retained']
 if mode=='busy':assert observed['result']['reason']=='repository-busy' and observed['result']['slot']=='slot-a'
 if mode=='throws':assert 'producer defect' in observed['result']['message']

def test_actual_work_branch_wraps_session_and_onpass(tmp_path):
 script=tmp_path/'wiring.ps1';script.write_text(r'''
$ErrorActionPreference='Stop';$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($args[0],[ref]$tokens,[ref]$errors)
$dispatch=$ast.Find({param($node)$node -is [Management.Automation.Language.SwitchStatementAst] -and $node.Condition.Extent.Text -eq '$Command'},$true)
$work=@($dispatch.Clauses|Where-Object {$_.Item1.Value -eq 'work'})[0].Item2
$claims=@($work.FindAll({param($node)$node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Invoke-QueueRepositoryClaim'},$true))
if($claims.Count -ne 1){throw 'actual work branch must acquire repository claim exactly once'}
$body=$claims[0].Extent.Text
if(-not $body.Contains('Invoke-QueueSessionClaim') -or -not $body.Contains('$claimed.onPass')){throw 'repository ownership must encompass session producer and OnPass'}
'bound'
''',encoding='utf-8')
 completed=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script),str(ROOT/'bin/queue.ps1')],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert completed.returncode==0,(completed.stdout,completed.stderr)
 assert completed.stdout.strip()=='bound'
