"""Releasing held work must preserve the evidence of every earlier attempt."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import time
import pytest

ROOT = Path(__file__).resolve().parents[1]


def test_release_then_retry_does_not_overwrite_attempt_logs(tmp_path):
    bin_dir = tmp_path / 'bin'
    bin_dir.mkdir()
    shutil.copy2(ROOT / 'bin/queue.ps1', bin_dir / 'queue.ps1')
    for sibling in ('owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw', 'check-command.ps1', 'placement.ps1', 'session-lease.ps1', 'repository-lease.ps1'):
        shutil.copy2(ROOT / 'bin' / sibling, bin_dir / sibling)
    (bin_dir / 'qc-tick.ps1').write_text('param($Queue,$Id,$Max)\nWrite-Output QC_ONLY\n')
    gate = tmp_path / 'gate.ps1'
    gate.write_text('''param($Dir,$Files,$BriefFile,$To,$Model,$Effort,$Check)
$countFile=Join-Path $Dir 'count.txt'
$n=if(Test-Path $countFile){1+[int](Get-Content $countFile)}else{1}
Set-Content $countFile $n
Set-Content (Join-Path $Dir 'result.txt') "result $n"
Write-Output "PRODUCTION_ATTEMPT_$n"
if($n -eq 1){exit 2}else{exit 0}
''', encoding='utf-8')
    work = tmp_path / 'work'
    work.mkdir()
    brief = tmp_path / 'brief.md'
    brief.write_text('Fixture task')
    queue = tmp_path / 'queue'
    inputs = tmp_path / 'input.jsonl'
    inputs.write_text(json.dumps({'id': 'repeat', 'itemId': '0.7', 'dir': str(work),
        'files': ['result.txt'], 'briefFile': str(brief), 'check': 'fixture',
        'to': 'fixture', 'model': 'fixture', 'pin': True}), encoding='utf-8')

    def invoke(*args):
        p = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive',
                            '-File', str(bin_dir / 'queue.ps1'), *args],
                           capture_output=True, text=True,
                           env={**os.environ, 'LOCALAPPDATA': str(tmp_path / 'local')},
                           creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        assert p.returncode == 0, p.stdout + p.stderr

    invoke('import', '-Queue', str(queue), '-From', str(inputs))
    invoke('work', '-Queue', str(queue), '-Slot', 'fixture', '-Gate', str(gate))
    held = json.loads((queue / 'held/repeat.json').read_text(encoding='utf-8-sig'))
    first_log = Path(held['history'][0]['log'])
    original = first_log.read_bytes()
    assert b'PRODUCTION_ATTEMPT_1' in original
    all_original_logs = {p: p.read_bytes() for p in (queue / 'logs').glob('*.log')}
    invoke('release', '-Queue', str(queue), '-Id', 'repeat')
    invoke('work', '-Queue', str(queue), '-Slot', 'fixture', '-Gate', str(gate))
    done = json.loads((queue / 'done/repeat.json').read_text(encoding='utf-8-sig'))
    assert len(done['history']) == 2
    assert done['history'][0]['log'] != done['history'][1]['log']
    assert first_log.read_bytes() == original
    assert all(p.read_bytes() == b for p, b in all_original_logs.items())
    second_log = Path(done['history'][1]['log']).read_bytes()
    assert b'PRODUCTION_ATTEMPT_2' in second_log
    assert b'QC_ONLY' not in second_log


def test_log_allocation_propagates_non_collision_io_failure(tmp_path):
    # A 255-character orchestration basename fits NTFS/ext4; its longer paired
    # production basename cannot. This produces a real second-open IO failure.
    logs = tmp_path / 'logs'
    logs.mkdir()
    script = tmp_path / 'allocation.ps1'
    script.write_text('''$ErrorActionPreference='Stop'
$ast=[Management.Automation.Language.Parser]::ParseFile($env:QUEUE_SOURCE,[ref]$null,[ref]$null)
$fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'New-AttemptLogPaths'},$true)
if(-not $fn){throw 'Allocator missing'}
Invoke-Expression $fn.Extent.Text
$Q=$env:FIXTURE_QUEUE
$completed=$false
try{$null=New-AttemptLogPaths ('x'*218);$completed=$true}
catch{Write-Output ('ALLOCATION_ERROR: '+$_.Exception.Message)}
if($completed){Write-Error 'Allocation unexpectedly succeeded';exit 3}
''', encoding='utf-8')
    p = subprocess.Popen([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(script)],
                         env={**os.environ, 'QUEUE_SOURCE': str(ROOT / 'bin/queue.ps1'),
                              'FIXTURE_QUEUE': str(tmp_path)},
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                         creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    repeated = False
    try:
        while p.poll() is None:
            if len(list(logs.iterdir())) > 1:
                repeated = True
                p.terminate()  # Exact owned fixture PID; repetition is already proven.
                break
            time.sleep(0.02)
        stdout, stderr = p.communicate()
    finally:
        if p.poll() is None:
            p.terminate()
            p.wait()
    assert not repeated, 'Permanent IO failure was retried and leaked new attempt logs'
    assert p.returncode == 0, stdout + stderr
    assert 'ALLOCATION_ERROR:' in stdout
    assert not list(logs.iterdir()), 'Failed paired allocation must clean its own empty reservation'


@pytest.mark.parametrize('collision', [False, True])
def test_allocation_reports_cleanup_failure_with_original_error(tmp_path, collision):
    # Inject failure only at the filesystem deletion boundary; the second open
    # still fails on the real filesystem. Neither error may disappear.
    (tmp_path / 'logs').mkdir()
    foreign = tmp_path / 'logs' / ('collision.' + '0' * 32 + '.production.log')
    if collision:
        foreign.write_bytes(b'foreign production evidence')
    script = tmp_path / 'cleanup-failure.ps1'
    script.write_text('''$ErrorActionPreference='Stop'
$ast=[Management.Automation.Language.Parser]::ParseFile($env:QUEUE_SOURCE,[ref]$null,[ref]$null)
$fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'New-AttemptLogPaths'},$true)
if(-not $fn){throw 'Allocator missing'}
$body=$fn.Extent.Text
if(-not $body.Contains('[IO.File]::Delete($log)')){throw 'Deletion fault-injection boundary changed; update fixture explicitly'}
function Fail-Cleanup { throw [IO.IOException]::new('INJECTED_CLEANUP_DENIED') }
$body=$body.Replace('[IO.File]::Delete($log)', 'Fail-Cleanup')
if($env:FIXTURE_COLLISION -eq '1'){$body=$body.Replace('[guid]::NewGuid()', '[guid]::Empty')}
Invoke-Expression $body
$Q=$env:FIXTURE_QUEUE
$piece=if($env:FIXTURE_COLLISION -eq '1'){'collision'}else{'x'*218}
try{$null=New-AttemptLogPaths $piece;throw 'Allocation unexpectedly succeeded'}
catch{Write-Output $_.Exception.ToString()}
''', encoding='utf-8')
    p = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(script)],
                       env={**os.environ, 'QUEUE_SOURCE': str(ROOT / 'bin/queue.ps1'),
                            'FIXTURE_QUEUE': str(tmp_path), 'FIXTURE_COLLISION': str(int(collision))}, capture_output=True, text=True,
                       creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    assert p.returncode == 0, p.stdout + p.stderr
    assert 'INJECTED_CLEANUP_DENIED' in p.stdout, 'Cleanup error was silently discarded'
    assert '.production.log' in p.stdout, 'Original paired-open error was discarded'
    if collision:
        assert foreign.read_bytes() == b'foreign production evidence'
