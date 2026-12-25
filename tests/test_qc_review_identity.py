"""A commit of another piece during a review does not void the review; a change to a reviewed file does."""
import json
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
NO_WINDOW = getattr(subprocess, 'CREATE_NO_WINDOW', 0)
HELPERS = ['accept-piece.py', 'review-acceptance.py', 'review-receipt.py', 'review-receipt-git.py', 'review-pack.py',
           'review-state.py', 'queue.ps1', 'owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw', 'qc-tick.ps1', 'check-command.ps1', 'placement.ps1']
COMMIT_ANOTHER_PIECE = '''Set-Content -LiteralPath (Join-Path '%(project)s' 'other.txt') -Value 'another piece'
git -C '%(project)s' add other.txt | Out-Null
git -C '%(project)s' commit -q -m 'another piece' | Out-Null
'''
CHANGE_REVIEWED_FILE = '''Set-Content -LiteralPath (Join-Path '%(project)s' 'source.txt') -Value 'changed after the evidence was built'
'''


def git(project, *args):
    done = subprocess.run([shutil.which('git'), '-C', str(project), *args], capture_output=True, creationflags=NO_WINDOW)
    assert done.returncode == 0, done.stderr
    return done.stdout.decode().strip()


def review_with_interference(tmp_path, monkeypatch, interference):
    """Run one review whose stand-in reviewer first runs the given PowerShell lines in the project."""
    project = tmp_path / 'project'; project.mkdir()
    (project / 'source.txt').write_text('reviewed source\n')
    git(project, 'init', '-b', 'main'); git(project, 'config', 'user.name', 'Fixture')
    git(project, 'config', 'user.email', 'fixture@example.invalid')
    git(project, 'add', '.'); git(project, 'commit', '-m', 'fixture')
    bin_dir = tmp_path / 'bin'; bin_dir.mkdir()
    for name in HELPERS:
        shutil.copy2(ROOT / 'bin' / name, bin_dir / name)
    queue = tmp_path / 'queue'; (queue / 'done').mkdir(parents=True)
    brief = tmp_path / 'brief.md'; brief.write_text('Complete production instructions\n')
    log = tmp_path / 'production.log'; log.write_text('Actual fixture check passed\n')
    producer = {'id': 'piece', 'dir': str(project), 'files': ['source.txt'], 'briefFile': str(brief), 'check': 'fixture check',
                'seq': 1, 'attempts': 1, 'history': [{'to': 'worker-1', 'model': 'fixture', 'rc': 0, 'log': str(log)}]}
    (queue / 'done/piece.json').write_text(json.dumps(producer), encoding='utf-8-sig')
    local = tmp_path / 'local'; config_dir = local / 'AIAgents'; config_dir.mkdir(parents=True)
    rule = config_dir / 'rule.md'; rule.write_text('Complete configured rule\n', encoding='utf-8')
    (config_dir / 'routing.json').write_text(json.dumps({'qc': {'to': ['worker-2'], 'model': 'fixture', 'effort': 'low',
        'rules': [rule.name], 'pythonExecutable': sys.executable}, 'leadOnly': 'NEVER_MATCH'}))
    monkeypatch.setenv('LOCALAPPDATA', str(local))
    # The stand-in gate interferes once, gives a valid verdict, then runs the real check.
    (bin_dir / 'piece.ps1').write_text('''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
%s
Set-Content -LiteralPath (Join-Path $Dir 'VERDICT.txt') -Value "ACCEPT`nReviewed deterministic fixture."
Push-Location $Dir
try { Invoke-Expression $Check } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 } finally { Pop-Location }
exit 0
''' % (interference % {'project': str(project)}))
    done = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(bin_dir / 'qc-tick.ps1'),
        '-Queue', str(queue)], capture_output=True, creationflags=NO_WINDOW)
    assert done.returncode == 0, done.stderr
    return project, queue, done.stdout.decode('utf-8', 'replace')


def test_a_commit_of_another_piece_during_review_keeps_the_review(tmp_path, monkeypatch):
    project, queue, output = review_with_interference(tmp_path, monkeypatch, COMMIT_ANOTHER_PIECE)
    assert (queue / 'accepted/piece.json').exists(), output
    receipt = json.loads((queue / 'qc/piece/ACCEPTANCE.json').read_text(encoding='utf-8-sig'))
    assert receipt['reviewed_git']['head'] == git(project, 'rev-parse', 'HEAD')
    assert set(receipt['reviewed_git']['files']) == {'source.txt'}


def test_a_change_to_a_reviewed_file_during_review_voids_the_review(tmp_path, monkeypatch):
    project, queue, output = review_with_interference(tmp_path, monkeypatch, CHANGE_REVIEWED_FILE)
    assert not (queue / 'accepted/piece.json').exists(), output
    assert not (queue / 'qc/piece/ACCEPTANCE.json').exists(), output
    assert (queue / 'done/piece.json').exists(), output
