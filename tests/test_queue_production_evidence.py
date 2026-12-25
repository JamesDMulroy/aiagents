"""Automatic QC output must not mutate the production evidence it reviews."""
import json
import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def test_review_output_does_not_change_production_pack(tmp_path):
    bin = tmp_path / 'bin'
    bin.mkdir()
    shutil.copy2(ROOT / 'bin/queue.ps1', bin / 'queue.ps1')
    for sibling in ('owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw', 'check-command.ps1', 'placement.ps1', 'session-lease.ps1', 'repository-lease.ps1'):
        shutil.copy2(ROOT / 'bin' / sibling, bin / sibling)
    (bin / 'qc-tick.ps1').write_text('''param($Queue,$Id,$Max)
$pack = & (Join-Path $PSScriptRoot 'queue.ps1') pack -Full -Queue $Queue -Id $Id
Set-Content -Encoding utf8 -LiteralPath (Join-Path $Queue 'reviewed-pack.txt') -Value $pack
Write-Output 'QC_APPEND_AFTER_SNAPSHOT'
''', encoding='utf-8')
    gate = tmp_path / 'gate.ps1'
    gate.write_text('''param($Dir,$Files,$BriefFile,$To,$Model,$Effort,$Check)
Set-Content -LiteralPath (Join-Path $Dir 'result.txt') 'produced result'
Write-Output 'PRODUCTION_CHECK_PASSED'
exit 0
''', encoding='utf-8')
    work = tmp_path / 'work'
    work.mkdir()
    brief = tmp_path / 'brief.md'
    brief.write_text('Create result.txt fixture.', encoding='utf-8')
    queue = tmp_path / 'queue'
    inputs = tmp_path / 'input.jsonl'
    inputs.write_text(json.dumps({'id': 'stable', 'itemId': '0.7', 'dir': str(work), 'files': ['result.txt'],
        'briefFile': str(brief), 'check': 'fixture-check', 'to': 'fixture', 'model': 'fixture', 'pin': True}), encoding='utf-8')
    wrapper = tmp_path / 'invoke.ps1'
    wrapper.write_text('''param($Command,$Queue,$From,$Slot,$Gate,$Id,[switch]$Full)
[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
& (Join-Path $PSScriptRoot 'bin/queue.ps1') @PSBoundParameters
exit $LASTEXITCODE
''', encoding='utf-8')
    def invoke(*args):
        p = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File',
            str(wrapper), *args], capture_output=True, text=True, encoding='utf-8',
            env={**os.environ, 'LOCALAPPDATA': str(tmp_path / 'local')},
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        assert p.returncode == 0, p.stdout + p.stderr
        return p.stdout
    invoke('import', '-Queue', str(queue), '-From', str(inputs))
    invoke('work', '-Queue', str(queue), '-Slot', 'fixture', '-Gate', str(gate))
    reviewed = (queue / 'reviewed-pack.txt').read_text(encoding='utf-8-sig').strip()
    current = invoke('pack', '-Full', '-Queue', str(queue), '-Id', 'stable').strip()
    assert current == reviewed, 'QC must not append to the production log bound into its evidence'
    assert 'PRODUCTION_CHECK_PASSED' in current
    assert 'QC_APPEND_AFTER_SNAPSHOT' not in current
    assert any('QC_APPEND_AFTER_SNAPSHOT' in p.read_text(encoding='utf-8-sig') for p in (queue / 'logs').glob('*.log'))
