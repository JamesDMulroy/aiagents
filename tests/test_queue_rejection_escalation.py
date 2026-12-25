"""QC rejection consumes the existing attempt and advances the declared tier."""
import json,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]

@pytest.mark.parametrize('prior_failures,attempts,expected_step,expected_failures,destination',[(0,1,0,1,'pending'),(1,2,1,0,'pending'),(1,4,1,0,'failed')])
def test_rejection_preserves_history_and_escalates(tmp_path,prior_failures,attempts,expected_step,expected_failures,destination):
 record={'id':'fixture','attempts':attempts,'maxAttempts':4,'step':0,'stepFails':prior_failures,'escalate':['cj:gpt-6.1-sol'],'history':[{'to':'cj','model':'gpt-6-luna','log':'preserved.log'}],'notes':[],'resumeFrom':{'to':'cj','log':'context.log'}}
 request=tmp_path/'piece.json';request.write_text(json.dumps(record))
 harness=tmp_path/'reject.ps1';harness.write_text(r'''
$ErrorActionPreference='Stop';$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($args[0],[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
$switch=$ast.Find({param($n)$n -is [Management.Automation.Language.SwitchStatementAst] -and $n.Condition.Extent.Text -eq '$Command'},$true)
$clause=@($switch.Clauses|Where-Object {$_.Item1.Value -eq 'reject'})
if($clause.Count -ne 1){throw 'expected actual reject clause'}
$script:piece=[IO.File]::ReadAllText($args[1])|ConvertFrom-Json -AsHashtable
function Get-Piece {param($State,$Id) return $script:piece}
function Save-Piece {param($State,$P) $script:saved=$P}
function Move-Piece {param($Id,$From,$To) $script:destination=$To;return $true}
function Write-QueueEvent {param($Event) $script:event=$Event}
$Q=Join-Path $PSScriptRoot 'queue';$null=New-Item -ItemType Directory -Force (Join-Path $Q 'done');Copy-Item -LiteralPath $args[1] (Join-Path $Q 'done' 'fixture.json')
$Id='fixture';$Note='specific QC defect';$rejectBody=$clause[0].Item2.Extent.Text;$null=& ([scriptblock]::Create($rejectBody.Substring(1,$rejectBody.Length-2)))
@{piece=$script:piece;destination=$script:destination;event=$script:event}|ConvertTo-Json -Depth 10 -Compress
''',encoding='utf-8')
 completed=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(harness),str(ROOT/'bin/queue.ps1'),str(request)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert completed.returncode==0,(completed.stdout,completed.stderr)
 outcome=json.loads(completed.stdout);rejected=outcome['piece']
 assert rejected['stepFails']==expected_failures
 assert rejected['step']==expected_step
 assert rejected['attempts']==attempts and rejected['maxAttempts']==4
 assert rejected['history']==record['history'] and rejected['resumeFrom']==record['resumeFrom']
 assert rejected['notes']==['specific QC defect']
 assert outcome['destination']==destination
