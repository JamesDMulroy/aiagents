"""Combine all validators against receipts produced by the actual QC pipeline."""
import base64
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture
def accepted(tmp_path, monkeypatch):
    candidate = ROOT / 'bin/review-acceptance.py'
    assert candidate.is_file(), 'review-acceptance.py is not implemented'
    project = tmp_path / 'project'; project.mkdir()
    source = project / 'source.txt'; source.write_text('reviewed source\n')
    def git(*args):
        p = subprocess.run([shutil.which('git'), '-C', str(project), *args], capture_output=True,
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        assert p.returncode == 0, p.stderr
    git('init', '-b', 'main'); git('config', 'user.name', 'Fixture'); git('config', 'user.email', 'fixture@example.invalid')
    git('add', '.'); git('commit', '-m', 'fixture')
    bin_dir = tmp_path / 'bin'; bin_dir.mkdir()
    for name in ['accept-piece.py', 'review-acceptance.py', 'review-receipt.py', 'review-receipt-git.py', 'review-pack.py', 'review-state.py', 'queue.ps1', 'owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw', 'qc-tick.ps1', 'check-command.ps1', 'placement.ps1']:
        shutil.copy2(ROOT / 'bin' / name, bin_dir / name)
    queue = tmp_path / 'queue'; (queue / 'done').mkdir(parents=True)
    brief = tmp_path / 'brief.md'; brief.write_text('Complete production instructions\n')
    log = tmp_path / 'production.log'; log.write_text('Actual fixture check passed\n')
    producer = {'id': 'piece', 'dir': str(project), 'files': ['source.txt'], 'briefFile': str(brief),
        'check': 'fixture check', 'seq': 1, 'attempts': 1, 'history': [{'to': 'fixture', 'model': 'fixture', 'rc': 0, 'log': str(log)}]}
    (queue / 'done/piece.json').write_text(json.dumps(producer), encoding='utf-8-sig')
    local = tmp_path / 'local'; config_dir = local / 'AIAgents'; config_dir.mkdir(parents=True)
    rule = config_dir / 'r\u00e8gle.md'; rule.write_text('Complete configured rule\n', encoding='utf-8')
    config = config_dir / 'routing.json'
    config.write_text(json.dumps({'qc': {'to': ['fixture'], 'model': 'fixture', 'effort': 'low',
        'rules': [rule.name], 'pythonExecutable': sys.executable}, 'leadOnly': 'NEVER_MATCH'}))
    monkeypatch.setenv('LOCALAPPDATA', str(local))
    (bin_dir / 'piece.ps1').write_text('''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
Set-Content -LiteralPath (Join-Path $Dir 'VERDICT.txt') -Value "ACCEPT`nReviewed deterministic fixture."
Push-Location $Dir
try { Invoke-Expression $Check } finally { Pop-Location }
exit 0
''')
    pwsh = shutil.which('pwsh')
    p = subprocess.run([pwsh, '-NoProfile', '-NonInteractive', '-File', str(bin_dir / 'qc-tick.ps1'),
        '-Queue', str(queue)], capture_output=True, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    assert p.returncode == 0, p.stderr
    assert (queue / 'accepted/piece.json').exists(), p.stdout
    receipt_path = queue / 'qc/piece/ACCEPTANCE.json'
    receipt = json.loads(receipt_path.read_text(encoding='utf-8-sig'))
    spec = importlib.util.spec_from_file_location('acceptance_fixture', bin_dir / candidate.name)
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    pack_result = subprocess.run([pwsh, '-NoProfile', '-NonInteractive', '-File', str(bin_dir / 'queue.ps1'),
        'pack', '-Full', '-Queue', str(queue), '-Id', 'piece', '-PackState', 'accepted'],
        capture_output=True, creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    assert pack_result.returncode == 0 and not pack_result.stderr
    pack = pack_result.stdout.decode('utf-8').strip()
    assert hashlib.sha256(pack.encode()).hexdigest() == receipt['pack_sha256']
    return locals()


@pytest.mark.parametrize('state', ['done', 'accepted'])
def test_actual_qc_receipt_passes_all_validators(accepted, state):
    b = accepted
    if state == 'done': (b['queue'] / 'accepted/piece.json').rename(b['queue'] / 'done/piece.json')
    before = (b['queue'] / state / 'piece.json').read_bytes()
    result = b['module'].validate_review(b['queue'], 'piece', config_path=b['config'], state=state)
    assert result['receipt'] == b['receipt']
    assert result['producer'] == b['producer']
    assert result['receipt_sha256'] == hashlib.sha256(b['receipt_path'].read_bytes()).hexdigest()
    assert (b['queue'] / state / 'piece.json').read_bytes() == before


def test_changed_production_log_invalidates_otherwise_stable_receipt(accepted):
    b = accepted; b['log'].write_text('Different production evidence')
    with pytest.raises(b['module'].ReviewAcceptanceError):
        b['module'].validate_review(b['queue'], 'piece', config_path=b['config'], state='accepted')


@pytest.mark.parametrize('target', ['producer', 'source'])
def test_change_during_pack_is_caught_by_final_recheck(accepted, target):
    b = accepted
    path = b['queue'] / 'accepted/piece.json' if target == 'producer' else b['source']
    path64 = base64.b64encode(str(path).encode()).decode()
    pack64 = base64.b64encode(b['pack'].encode()).decode()
    (b['bin_dir'] / 'queue.ps1').write_text("$p=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + path64 + "')); [IO.File]::AppendAllText($p,'changed'); [Console]::Out.Write([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('" + pack64 + "')))")
    with pytest.raises(b['module'].ReviewAcceptanceError):
        b['module'].validate_review(b['queue'], 'piece', config_path=b['config'], state='accepted')
