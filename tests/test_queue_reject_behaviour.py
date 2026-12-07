"""The reject action records QC feedback and respects the retry allowance."""
import json
import os
from pathlib import Path
import shutil
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[1]


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='PowerShell 7 is required')
def test_reject_without_note_is_refused(tmp_path):
    _reject_fixture(tmp_path, attempts=1, max_attempts=3)
    result = _invoke(tmp_path, 'reject', '-Id', 'reject-piece')
    assert result.returncode != 0
    assert 'reject needs -Note' in result.stdout + result.stderr
    assert (tmp_path / 'queue/done/reject-piece.json').exists()


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='PowerShell 7 is required')
def test_reject_with_attempts_left_goes_back_to_pending(tmp_path):
    _reject_fixture(tmp_path, attempts=1, max_attempts=3)
    result = _invoke(tmp_path, 'reject', '-Id', 'reject-piece', '-Note', 'bad result')
    assert result.returncode == 0, result.stdout + result.stderr
    piece = json.loads((tmp_path / 'queue/pending/reject-piece.json').read_text(
        encoding='utf-8-sig'))
    assert piece['notes'][-1] == 'bad result'
    assert 'state=pending' in result.stdout
    events = tmp_path / 'queue/events.jsonl'
    assert events.exists()
    last_event = json.loads(events.read_text(encoding='utf-8').splitlines()[-1])
    assert last_event['event'] == 'rejected'
    assert last_event['id'] == 'reject-piece'
    assert last_event['note'] == 'bad result'


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='PowerShell 7 is required')
def test_reject_with_attempts_used_up_goes_to_failed(tmp_path):
    _reject_fixture(tmp_path, attempts=3, max_attempts=3)
    result = _invoke(tmp_path, 'reject', '-Id', 'reject-piece', '-Note', 'bad result')
    assert result.returncode == 0, result.stdout + result.stderr
    piece = json.loads((tmp_path / 'queue/failed/reject-piece.json').read_text(
        encoding='utf-8-sig'))
    assert piece['maxAttempts'] == 3
    assert 'state=failed' in result.stdout


def _reject_fixture(tmp_path, attempts, max_attempts):
    bin_dir = tmp_path / 'bin'
    bin_dir.mkdir()
    shutil.copy2(ROOT / 'bin/queue.ps1', bin_dir / 'queue.ps1')
    shutil.copy2(ROOT / 'bin/check-command.ps1', bin_dir / 'check-command.ps1')
    shutil.copy2(ROOT / 'bin/placement.ps1', bin_dir / 'placement.ps1')
    brief =tmp_path / 'brief.md'
    brief.write_text('Fixture task', encoding='utf-8')
    work = tmp_path / 'work'
    work.mkdir()
    source = tmp_path / 'input.jsonl'
    record = {
        'id': 'reject-piece', 'itemId': '0.7', 'dir': str(work),
        'files': ['result.txt'], 'briefFile': str(brief), 'check': 'fixture',
        'to': 'fixture', 'model': 'fixture', 'pin': True,
    }
    source.write_text(json.dumps(record), encoding='utf-8')
    result = _invoke(tmp_path, 'import', '-From', str(source))
    assert result.returncode == 0, result.stdout + result.stderr
    pending = tmp_path / 'queue/pending/reject-piece.json'
    piece = json.loads(pending.read_text(encoding='utf-8-sig'))
    piece['attempts'] = attempts
    piece['maxAttempts'] = max_attempts
    done = tmp_path / 'queue/done/reject-piece.json'
    done.parent.mkdir(exist_ok=True)
    done.write_text(json.dumps(piece), encoding='utf-8')
    pending.unlink()


def _invoke(tmp_path, *args):
    script = tmp_path / 'bin/queue.ps1'
    return subprocess.run(
        [shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(script),
         args[0], '-Queue', str(tmp_path / 'queue'), *args[1:]],
        capture_output=True, text=True,
        env={**os.environ, 'LOCALAPPDATA': str(tmp_path / 'local')},
        creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0),
    )
