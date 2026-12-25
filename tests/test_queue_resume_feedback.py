"""Actual gate invocation: retry feedback, session continuity, and hidden launch."""
import json, pathlib, shutil, subprocess
import pytest
ROOT=pathlib.Path(__file__).resolve().parents[1]
PWSH=shutil.which('pwsh.exe') or shutil.which('pwsh') or 'C:/Program Files/PowerShell/7/pwsh.exe'
def invoke(tmp_path, *, history=False, notes=False, route='cj', custom=False, missing=False, invalid_directory=False, seed=False, seed_account="cj", bad_seed=False):
    brief=tmp_path/'brief.md';brief.write_text('Implement only the specified function.')
    log=tmp_path/'previous.log';log.write_text('piece: to=cj model=gpt-6-luna steps=1 tokens=1k secs=1 result=pass session=11111111-1111-4111-8111-111111111111\n' if not missing else 'worker interrupted without a gate footer')
    gate=tmp_path/'gate.ps1';gate.write_text('param($Dir,$Files,$BriefFile,$To,$Model,$Effort,$Check,$Session,[switch]$Doc)\n@{session=$Session;doc=[bool]$Doc;brief=(Get-Content -Raw $BriefFile);to=$To}|ConvertTo-Json -Compress|Set-Content (Join-Path $Dir "observed.json"); "gate-output";[Console]::Error.WriteLine("gate-error");exit 0')
    p={'id':'example','dir':str(tmp_path),'files':['PLAN.json'],'briefFile':str(brief),'check':'python validator.py','doc':True,'effort':'medium','attempts':1,'notes':['Correct the third repair round.'] if notes else [],'history':[{'to':'cj','model':'gpt-6-luna','rc':0,'log':str(log)}] if history else []}
    if seed:
        seed_log=tmp_path/'seed.log';seed_log.write_text('invalid footer' if bad_seed else 'piece: to=cj model=gpt-6-luna steps=1 tokens=1k secs=1 result=pass session=22222222-2222-4222-8222-222222222222\n')
        p['resumeFrom']={'to':seed_account,'log':str(seed_log)}
    if invalid_directory:p['dir']=str(tmp_path/'missing-directory')
    if custom:p['run']='throw "custom command must not execute"'
    (tmp_path/'piece.json').write_text(json.dumps(p));script=tmp_path/'invoke.ps1'
    script.write_text('''$ErrorActionPreference='Stop'
param()
$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($env:QUEUE_SOURCE,[ref]$tokens,[ref]$errors)
foreach($name in @('Get-PieceResumeSession','Get-RetryBriefText','Invoke-QueueGateProcess','Invoke-Piece')){$f=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true);if(-not $f){throw "Missing function $name"};$probe=Join-Path $PSScriptRoot 'definitions.ps1';$f.Extent.Text|Set-Content -LiteralPath $probe;foreach($helper in 'owned-command.ps1','owned-command.py','hidden-worker.pyw'){Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $env:QUEUE_SOURCE) $helper) -Destination $PSScriptRoot -Force};. $probe}
$Q=$PSScriptRoot;$Gate=Join-Path $Q 'gate.ps1';New-Item -ItemType Directory -Force (Join-Path $Q 'briefs')|Out-Null
$p=Get-Content -Raw (Join-Path $Q 'piece.json')|ConvertFrom-Json -AsHashtable
try{$rc=Invoke-Piece $p (Join-Path $Q 'attempt.log') @{to=$env:TEST_ROUTE;model='gpt-6-luna'};@{rc=$rc}|ConvertTo-Json|Set-Content (Join-Path $Q 'result.json')}catch{@{error=$_.Exception.Message}|ConvertTo-Json|Set-Content (Join-Path $Q 'result.json')}
'''.replace("$ErrorActionPreference='Stop'\nparam()","$ErrorActionPreference='Stop'"))
    import os
    env=dict(os.environ,QUEUE_SOURCE=str(ROOT/'bin/queue.ps1'),TEST_ROUTE=route)
    run=subprocess.run([PWSH,'-NoProfile','-NonInteractive','-File',str(script)],capture_output=True,text=True,env=env,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert run.returncode==0,run.stdout+run.stderr
    return json.loads((tmp_path/'result.json').read_text(encoding='utf-8-sig')),tmp_path

def test_first_attempt_preserves_doc_and_full_output(tmp_path):
    result,p=invoke(tmp_path);assert result['rc']==0
    observed=json.loads((p/'observed.json').read_text(encoding='utf-8-sig'));assert observed['doc'] and not observed['session']
    output=(p/'attempt.log').read_text(encoding='utf-8-sig');assert 'gate-output' in output and 'gate-error' in output

def test_retry_resumes_and_includes_reviewer_note(tmp_path):
    result,p=invoke(tmp_path,history=True,notes=True);assert result['rc']==0
    observed=json.loads((p/'observed.json').read_text(encoding='utf-8-sig'));assert observed['session']=='11111111-1111-4111-8111-111111111111';assert 'Correct the third repair round.' in observed['brief']

def test_account_change_does_not_resume_foreign_session(tmp_path):
    result,p=invoke(tmp_path,history=True,route='cf');assert result['rc']==0
    assert not json.loads((p/'observed.json').read_text(encoding='utf-8-sig'))['session']

def test_missing_same_account_session_stops_before_launch(tmp_path):
    result,p=invoke(tmp_path,history=True,missing=True);assert 'session' in result['error'].lower();assert not (p/'observed.json').exists()

def test_custom_retry_cannot_discard_feedback(tmp_path):
    result,p=invoke(tmp_path,history=True,notes=True,custom=True);assert 'custom' in result['error'].lower() and 'retry' in result['error'].lower();assert not (p/'observed.json').exists()


def test_success_merges_and_removes_temporary_stderr(tmp_path):
    result,p=invoke(tmp_path);assert result['rc']==0
    assert not list(p.glob('attempt.log.*.stderr'))


def test_start_failure_preserves_error_and_removes_temporary_stderr(tmp_path):
    result,p=invoke(tmp_path,invalid_directory=True)
    assert result['error'] and not (p/'observed.json').exists()
    assert (p/'attempt.log').exists()
    assert not list(p.glob('attempt.log.*.stderr'))
