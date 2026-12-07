import json,os,shutil,subprocess
from pathlib import Path
import pytest
SOURCE=Path(__file__).resolve().parents[1] / 'bin/piece.ps1'

def run(script,tmp_path):
    env=dict(os.environ,LOCALAPPDATA=str(tmp_path/'local'),TEST_DIR=str(tmp_path),PIECE_SOURCE=str(SOURCE))
    return subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-Command',script],env=env,capture_output=True,text=True,creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)

def run_file(script_path,tmp_path):
    env=dict(os.environ,LOCALAPPDATA=str(tmp_path/'local'),TEST_DIR=str(tmp_path),PIECE_SOURCE=str(SOURCE))
    return subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script_path)],env=env,capture_output=True,text=True,creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)

@pytest.mark.parametrize('result',['pass','fail','stopped'])
def test_finished_history_does_not_permanently_own_a_file(tmp_path,result):
    data=tmp_path/'local'/'AIAgents';data.mkdir(parents=True)
    (data/'pieces.jsonl').write_text(json.dumps({'dir':str(tmp_path),'files':['VERDICT.txt'],'result':result,'session':'prior-finished-session'})+'\n')
    setup=r'''
$To='cj';$Model='gpt-6-luna';$Effort='medium';$Dir=$env:TEST_DIR;$Files=@('VERDICT.txt');$Session='';$MaxSteps=15
$PSBoundParameters['To']=$To;$PSBoundParameters['Model']=$Model;$PSBoundParameters['Effort']=$Effort
'''
    # The extracted code relies on $PSScriptRoot for real app support files.
    # Give it a temporary bin/ layout with those actual files, so its paths
    # resolve as they do when bin/piece.ps1 runs.
    temp_bin=tmp_path/'bin'; temp_src=tmp_path/'src'
    temp_bin.mkdir(); temp_src.mkdir()
    shutil.copy2(SOURCE.parent/'check-command.ps1',temp_bin/'check-command.ps1')
    shutil.copy2(SOURCE.parent/'piece-prompt.ps1',temp_bin/'piece-prompt.ps1')
    shutil.copy2(SOURCE.parents[1]/'src'/'settings.ps1',temp_src/'settings.ps1')
    runner=temp_bin/'preflight.ps1'
    source=SOURCE.read_text(encoding='utf-8')
    start_marker="$ErrorActionPreference = 'Stop'"
    end_marker='# ---- size gate'
    start=source.find(start_marker)
    end=source.find(end_marker)
    assert start >= 0, "preflight start marker missing"
    assert end >= 0, "preflight end marker missing"
    assert end > start, "preflight markers are out of order"
    preflight=source[start:end]
    runner.write_text(setup+preflight+"\n'PREFLIGHT_OK'\n",encoding='utf-8')
    r=run_file(runner,tmp_path)
    assert r.returncode==0,r.stdout+r.stderr
    assert 'PREFLIGHT_OK' in r.stdout

def test_live_process_lock_still_refuses_duplicate_owner(tmp_path):
    script=r'''
$ErrorActionPreference='Stop'
$ast=[System.Management.Automation.Language.Parser]::ParseFile($env:PIECE_SOURCE,[ref]$null,[ref]$null)
foreach($name in @('Test-PieceLockFree','Enter-PieceLock','Exit-PieceLock')) {
 $f=$ast.Find({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
 if(-not $f){throw "missing $name"};Invoke-Expression $f.Extent.Text
}
function Refuse($Why){throw $Why}
try {
 Enter-PieceLock $env:TEST_DIR
 $rejected=$false
 try{Enter-PieceLock $env:TEST_DIR}catch{if($_.Exception.Message -match 'already running'){$rejected=$true}else{throw}}
 if(-not $rejected){throw 'live duplicate owner was allowed'}
}finally{Exit-PieceLock}
'LIVE_LOCK_OK'
'''
    r=run(script,tmp_path)
    assert r.returncode==0,r.stdout+r.stderr
    assert 'LIVE_LOCK_OK' in r.stdout
