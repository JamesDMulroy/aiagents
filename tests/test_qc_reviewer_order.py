"""A piece is reviewed first by a worker that did not produce it."""
import json
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

ROOT = Path(__file__).resolve().parents[1]
NO_WINDOW = getattr(subprocess, 'CREATE_NO_WINDOW', 0)


def run_review(tmp_path, monkeypatch, producer_worker, reviewers):
    project = tmp_path / 'project'; project.mkdir()
    (project / 'source.txt').write_text('reviewed source\n')
    def git(*args):
        p = subprocess.run([shutil.which('git'), '-C', str(project), *args], capture_output=True, creationflags=NO_WINDOW)
        assert p.returncode == 0, p.stderr
    git('init', '-b', 'main'); git('config', 'user.name', 'Fixture'); git('config', 'user.email', 'fixture@example.invalid')
    git('add', '.'); git('commit', '-m', 'fixture')
    bin_dir = tmp_path / 'bin'; bin_dir.mkdir()
    for name in ['accept-piece.py', 'review-acceptance.py', 'review-receipt.py', 'review-receipt-git.py', 'review-pack.py',
                 'review-state.py', 'queue.ps1', 'owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw', 'qc-tick.ps1', 'check-command.ps1', 'placement.ps1']:
        shutil.copy2(ROOT / 'bin' / name, bin_dir / name)
    queue = tmp_path / 'queue'; (queue / 'done').mkdir(parents=True)
    brief = tmp_path / 'brief.md'; brief.write_text('Complete production instructions\n')
    log = tmp_path / 'production.log'; log.write_text('Actual fixture check passed\n')
    producer = {'id': 'piece', 'dir': str(project), 'files': ['source.txt'], 'briefFile': str(brief), 'check': 'fixture check',
                'seq': 1, 'attempts': 1, 'history': [{'to': producer_worker, 'model': 'fixture', 'rc': 0, 'log': str(log)}]}
    (queue / 'done/piece.json').write_text(json.dumps(producer), encoding='utf-8-sig')
    local = tmp_path / 'local'; config_dir = local / 'AIAgents'; config_dir.mkdir(parents=True)
    rule = config_dir / 'rule.md'; rule.write_text('Complete configured rule\n', encoding='utf-8')
    (config_dir / 'routing.json').write_text(json.dumps({'qc': {'to': reviewers, 'model': 'fixture', 'effort': 'low',
        'rules': [rule.name], 'pythonExecutable': sys.executable}, 'leadOnly': 'NEVER_MATCH'}))
    monkeypatch.setenv('LOCALAPPDATA', str(local))
    asked = tmp_path / 'asked.txt'
    # The stand-in gate records which worker was asked, then gives a valid verdict.
    (bin_dir / 'piece.ps1').write_text('''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
Add-Content -LiteralPath '%s' -Value $To
Set-Content -LiteralPath (Join-Path $Dir 'VERDICT.txt') -Value "ACCEPT`nReviewed deterministic fixture."
Push-Location $Dir
try { Invoke-Expression $Check } finally { Pop-Location }
exit 0
''' % str(asked))
    p = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(bin_dir / 'qc-tick.ps1'),
        '-Queue', str(queue)], capture_output=True, creationflags=NO_WINDOW)
    assert p.returncode == 0, p.stderr
    assert asked.exists(), p.stdout
    return asked.read_text(encoding='utf-8-sig').split()


@pytest.mark.parametrize('producer_worker, reviewers, first', [
    ('one', ['one', 'two'], 'two'),
    ('two', ['one', 'two'], 'one'),
    ('other', ['one', 'two'], 'one'),
    ('one', ['one'], 'one'),
])
def test_the_first_reviewer_is_not_the_producer_when_another_is_configured(tmp_path, monkeypatch, producer_worker, reviewers, first):
    assert run_review(tmp_path, monkeypatch, producer_worker, reviewers)[0] == first
