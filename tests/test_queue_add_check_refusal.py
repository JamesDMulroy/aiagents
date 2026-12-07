"""queue.ps1 add refuses a check that runs a script by its file name, before a slot is spent; covers ops-0p17-05."""
import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
QUEUE = ROOT / 'bin' / 'queue.ps1'


def add_piece_text():
    text = QUEUE.read_text(encoding='utf-8')
    start = text.index('function Add-Piece')
    end = text.index('function Test-Eligible', start)
    return text[start:end]


def test_add_piece_uses_shared_check_command_guard():
    body = add_piece_text()
    assert 'Assert-CheckCommandSafe' in body
    assert re.search(r'(?m)^\s*\.\s+.*check-command\.ps1', body), 'Add-Piece must dot-source check-command.ps1'


def run_add(tmp_path, check):
    queue = tmp_path / 'queue'
    workdir = tmp_path / 'work'
    workdir.mkdir(exist_ok=True)
    local = tmp_path / 'localappdata'
    local.mkdir(exist_ok=True)
    brief = tmp_path / 'brief.md'
    brief.write_text('Write a.py.\n', encoding='utf-8')
    env = dict(os.environ, LOCALAPPDATA=str(local))
    cmd = [
        shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(QUEUE), 'add',
        '-Queue', str(queue), '-Id', 't1', '-ItemId', 'item-1', '-Dir', str(workdir),
        '-Files', 'a.py', '-BriefFile', str(brief), '-Check', check,
        '-To', 'cj', '-Model', 'm', '-Effort', 'low',
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, env=env,
                          creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    return proc, queue / 'pending' / 't1.json'


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='pwsh is not installed')
def test_add_refuses_check_that_runs_script_by_file_name(tmp_path):
    proc, piece = run_add(tmp_path, './check.ps1')
    assert proc.returncode != 0, (proc.stdout, proc.stderr)
    assert 'interpreter' in proc.stdout + proc.stderr
    assert not piece.exists()


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='pwsh is not installed')
def test_add_accepts_check_with_explicit_interpreter(tmp_path):
    proc, piece = run_add(tmp_path, 'python -m pytest')
    assert proc.returncode == 0, (proc.stdout, proc.stderr)
    assert piece.is_file()
