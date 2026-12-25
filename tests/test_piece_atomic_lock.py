"""Real competing processes must never own the same piece directory together."""
import os
from pathlib import Path
import shutil
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]

def wait_for(paths, workers):
    deadline = time.monotonic() + 60  # Test failure deadline, not a runtime lock timeout.
    while not all(p.exists() for p in paths):
        assert time.monotonic() < deadline, 'Test processes failed to reach rendezvous'
        assert all(p.poll() is None for p in workers), 'A contender exited before recording its result'
        time.sleep(.02)

def test_simultaneous_contenders_have_one_owner_then_release(tmp_path):
    directory = tmp_path / 'work'; directory.mkdir()
    script = tmp_path / 'contender.ps1'
    script.write_text(r'''$ErrorActionPreference='Stop'
$ast=[System.Management.Automation.Language.Parser]::ParseFile($env:PIECE_SOURCE,[ref]$null,[ref]$null)
foreach($name in @('Test-PieceLockFree','Enter-PieceLock','Exit-PieceLock')) {
 $f=$ast.Find({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
 if(-not $f){throw "missing $name"};Invoke-Expression $f.Extent.Text
}
function Refuse($Why){throw $Why}
[IO.File]::WriteAllText($env:LOCK_READY,'ready')
while(-not [IO.File]::Exists($env:LOCK_GO)){Start-Sleep -Milliseconds 10}
$owned=$false
try {
 try { Enter-PieceLock $env:LOCK_DIR; $owned=$true; $result='owner' }
 catch { if($_.Exception.Message -notmatch 'already running'){throw}; $result='refused' }
 [IO.File]::WriteAllText($env:LOCK_RESULT,$result)
 while(-not [IO.File]::Exists($env:LOCK_RELEASE)){Start-Sleep -Milliseconds 10}
}finally {if($owned){Exit-PieceLock}}
''', encoding='utf-8')
    workers=[]; handles=[]
    try:
        for i in range(8):  # Exercise simultaneous claims from duplicate/parallel slots.
            out=(tmp_path/f'{i}.out').open('wb'); err=(tmp_path/f'{i}.err').open('wb'); handles.extend([out,err])
            env=dict(os.environ, LOCALAPPDATA=str(tmp_path/'local'), PIECE_SOURCE=str(ROOT/'bin/piece.ps1'),
                     LOCK_DIR=str(directory), LOCK_READY=str(tmp_path/f'{i}.ready'), LOCK_GO=str(tmp_path/'go'),
                     LOCK_RESULT=str(tmp_path/f'{i}.result'), LOCK_RELEASE=str(tmp_path/'release'))
            workers.append(subprocess.Popen([shutil.which('pwsh') or 'pwsh','-NoProfile','-NonInteractive','-File',str(script)],
                env=env,stdin=subprocess.DEVNULL,stdout=out,stderr=err,
                creationflags=subprocess.CREATE_NO_WINDOW if os.name=='nt' else 0))
        wait_for([tmp_path/f'{i}.ready' for i in range(8)],workers)
        (tmp_path/'go').touch()
        wait_for([tmp_path/f'{i}.result' for i in range(8)],workers)
        results=[(tmp_path/f'{i}.result').read_text() for i in range(8)]
        assert results.count('owner') == 1, results
    finally:
        (tmp_path/'release').touch(); (tmp_path/'go').touch()
        for child in workers:
            try: child.wait(timeout=15)
            except subprocess.TimeoutExpired: child.kill(); child.wait()
        for handle in handles: handle.close()
    assert all(p.returncode==0 for p in workers), [p.read_text() for p in tmp_path.glob('*.err')]
    # A stable empty synchronization file is valid infrastructure. Deleting its
    # pathname during handoff can split ownership across two different files.
    for lock in (tmp_path/'local'/'AIAgents'/'locks').glob('*.lock'):
        assert not lock.read_bytes().strip(), 'Released lock retains active owner metadata'
    # Reacquire using the real contender after all original owners exited.
    env['LOCK_READY']=str(tmp_path/'next.ready');env['LOCK_RESULT']=str(tmp_path/'next.result')
    next_run=subprocess.run([shutil.which('pwsh') or 'pwsh','-NoProfile','-NonInteractive','-File',str(script)],
        env=env,capture_output=True,text=True,creationflags=subprocess.CREATE_NO_WINDOW if os.name=='nt' else 0)
    assert next_run.returncode==0,next_run.stdout+next_run.stderr
    assert (tmp_path/'next.result').read_text()=='owner'

def test_existing_live_pid_metadata_is_not_overwritten(tmp_path):
    script = tmp_path / 'legacy-owner.ps1'
    script.write_text(r'''$ErrorActionPreference='Stop'
$ast=[System.Management.Automation.Language.Parser]::ParseFile($env:PIECE_SOURCE,[ref]$null,[ref]$null)
foreach($name in @('Test-PieceLockFree','Enter-PieceLock','Exit-PieceLock')) {
 $f=$ast.Find({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
 Invoke-Expression $f.Extent.Text
}
function Refuse($Why){throw $Why}
$resolved=(Resolve-Path $env:LOCK_DIR).ProviderPath.ToLowerInvariant()
$sha=[Security.Cryptography.SHA1]::Create()
try{$digest=$sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($resolved))}finally{$sha.Dispose()}
$name=(($digest|ForEach-Object {$_.ToString('x2')}) -join '')+'.lock'
$folder=Join-Path $env:LOCALAPPDATA 'AIAgents/locks'
$null=New-Item -ItemType Directory -Force $folder
$path=Join-Path $folder $name
$original=@{pid=$PID;startTime=(Get-Process -Id $PID).StartTime.ToString('o')}|ConvertTo-Json -Compress
[IO.File]::WriteAllText($path,$original)
$refused=$false
try {try{Enter-PieceLock $env:LOCK_DIR}catch{if($_.Exception.Message -match 'already running'){$refused=$true}else{throw}}}
finally{Exit-PieceLock}
if(-not $refused){throw 'Existing live PID owner was overwritten'}
if([IO.File]::ReadAllText($path) -ne $original){throw 'Existing owner metadata changed'}
''', encoding='utf-8')
    result=subprocess.run([shutil.which('pwsh') or 'pwsh','-NoProfile','-NonInteractive','-File',str(script)],
        env=dict(os.environ,PIECE_SOURCE=str(ROOT/'bin/piece.ps1'),LOCALAPPDATA=str(tmp_path/'local'),LOCK_DIR=str(tmp_path)),
        capture_output=True,text=True,creationflags=subprocess.CREATE_NO_WINDOW if os.name=='nt' else 0)
    assert result.returncode==0,result.stdout+result.stderr

def test_legacy_writer_cannot_replace_a_current_owner_path(tmp_path):
    if os.name!='nt':
        import pytest
        pytest.skip('Windows sharing semantics exercised by this Windows gate')
    script=tmp_path/'replace-owner.ps1'
    script.write_text(r'''$ErrorActionPreference='Stop'
$ast=[System.Management.Automation.Language.Parser]::ParseFile($env:PIECE_SOURCE,[ref]$null,[ref]$null)
foreach($name in @('Test-PieceLockFree','Enter-PieceLock','Exit-PieceLock')) {
 $f=$ast.Find({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
 Invoke-Expression $f.Extent.Text
}
function Refuse($Why){throw $Why}
# A legacy contender may have checked the absent/stale path before this claim.
Enter-PieceLock $env:LOCK_DIR
try {
 $replacement=Join-Path $env:LOCK_DIR 'legacy.tmp'
 [IO.File]::WriteAllText($replacement,'legacy replacement')
 $replaced=$false
 try {Move-Item -LiteralPath $replacement -Destination $script:PieceLockPath -Force -ErrorAction Stop; $replaced=$true}
 catch [IO.IOException] {}
 if($replaced){throw 'Legacy writer replaced the path of a live owner'}
}finally{Exit-PieceLock}
''',encoding='utf-8')
    result=subprocess.run([shutil.which('pwsh') or 'pwsh','-NoProfile','-NonInteractive','-File',str(script)],
        env=dict(os.environ,PIECE_SOURCE=str(ROOT/'bin/piece.ps1'),LOCALAPPDATA=str(tmp_path/'local'),LOCK_DIR=str(tmp_path)),
        capture_output=True,text=True,creationflags=subprocess.CREATE_NO_WINDOW)
    assert result.returncode==0,result.stdout+result.stderr
