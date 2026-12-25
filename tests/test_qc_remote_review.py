"""With a worker machine set, the reviewer runs there through the remote gate, never on the control machine."""
import json
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

ROOT = Path(__file__).resolve().parents[1]
NO_WINDOW = getattr(subprocess, 'CREATE_NO_WINDOW', 0)

STAND_IN = '''param($Machine,$To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
Add-Content -LiteralPath '%s' -Value "%s|$Machine|$(Test-Path -LiteralPath (Join-Path $Dir '.git'))|$((Get-Content -Raw -LiteralPath $BriefFile) -match 'EVIDENCE.md \\(in the working folder\\)')"
Set-Content -LiteralPath (Join-Path $Dir 'VERDICT.txt') -Value "ACCEPT`nReviewed deterministic fixture."
Push-Location $Dir
try { Invoke-Expression $Check } finally { Pop-Location }
exit 0
'''


def run_review(tmp_path, monkeypatch, machine_setting, machine_env):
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
                'seq': 1, 'attempts': 1, 'history': [{'to': 'other', 'model': 'fixture', 'rc': 0, 'log': str(log)}]}
    (queue / 'done/piece.json').write_text(json.dumps(producer), encoding='utf-8-sig')
    local = tmp_path / 'local'; config_dir = local / 'AIAgents'; config_dir.mkdir(parents=True)
    rule = config_dir / 'rule.md'; rule.write_text('Complete configured rule\n', encoding='utf-8')
    qc = {'to': ['one'], 'model': 'fixture', 'effort': 'low', 'rules': [rule.name], 'pythonExecutable': sys.executable}
    if machine_setting:
        qc['machine'] = machine_setting
    (config_dir / 'routing.json').write_text(json.dumps({'qc': qc, 'leadOnly': 'NEVER_MATCH'}))
    monkeypatch.setenv('LOCALAPPDATA', str(local))
    if machine_env:
        monkeypatch.setenv('AIAGENTS_REMOTE_MACHINE', machine_env)
    else:
        monkeypatch.delenv('AIAGENTS_REMOTE_MACHINE', raising=False)
    asked = tmp_path / 'asked.txt'
    # Two stand-in gates record which of them was asked, for which machine, then give a valid verdict.
    (bin_dir / 'piece.ps1').write_text(STAND_IN % (str(asked), 'local'))
    (bin_dir / 'remote-gate.ps1').write_text(STAND_IN % (str(asked), 'remote'))
    p = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(bin_dir / 'qc-tick.ps1'),
        '-Queue', str(queue)], capture_output=True, creationflags=NO_WINDOW)
    assert p.returncode == 0, p.stderr
    assert asked.exists(), p.stdout
    return asked.read_text(encoding='utf-8-sig').split()[0].split('|')


def test_without_a_machine_the_local_gate_reviews(tmp_path, monkeypatch):
    gate, machine, has_repo, brief_is_relative = run_review(tmp_path, monkeypatch, '', '')
    assert gate == 'local' and machine == ''
    assert has_repo == 'False' and brief_is_relative == 'False'


@pytest.mark.parametrize('machine_setting, machine_env, expected', [
    ('box-set', '', 'box-set'),
    ('', 'box-env', 'box-env'),
    ('box-set', 'box-env', 'box-env'),
])
def test_with_a_machine_the_remote_gate_reviews_there(tmp_path, monkeypatch, machine_setting, machine_env, expected):
    gate, machine, has_repo, brief_is_relative = run_review(tmp_path, monkeypatch, machine_setting, machine_env)
    assert gate == 'remote' and machine == expected
    # The review folder is a repository the remote gate can send, and the brief names the evidence by a relative path.
    assert has_repo == 'True' and brief_is_relative == 'True'
