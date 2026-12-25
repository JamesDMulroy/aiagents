"""Rejecting a piece must not create a retry brief the gate will refuse."""
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
QUEUE = ROOT / 'bin' / 'queue.ps1'


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='pwsh is not installed')
def test_reject_note_respects_retry_brief_limit(tmp_path):
    local = tmp_path / 'localappdata'
    local.mkdir()
    brief = tmp_path / 'brief.md'
    brief.write_text('b' * 11600, encoding='utf-8')
    env = dict(os.environ, LOCALAPPDATA=str(local))

    def fresh_queue(name, brief_file=brief):
        q = tmp_path / name
        (q / 'done').mkdir(parents=True)
        piece = {'id': 't1', 'briefFile': str(brief_file), 'attempts': 0, 'maxAttempts': 3,
                 'stepFails': 0, 'step': 0, 'escalate': [], 'notes': [], 'files': ['a.py'],
                 'dir': str(tmp_path), 'history': []}
        if brief_file is None:
            piece.pop('briefFile')
        path = q / 'done' / 't1.json'
        path.write_text(json.dumps(piece), encoding='utf-8')
        return q, path

    def reject(q, note, *extra):
        return subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(QUEUE),
                               'reject', '-Queue', str(q), '-Id', 't1', '-Note', note, *extra],
                              capture_output=True, text=True, env=env,
                              creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))

    q, piece_path = fresh_queue('queue-long-note')
    original = piece_path.read_bytes()
    events = q / 'events.jsonl'
    proc = reject(q, 'n' * 600)
    message = proc.stdout + proc.stderr
    assert proc.returncode != 0, message
    assert '12000' in message and 'largest note length' in message.lower()
    assert (q / 'done' / 't1.json').read_bytes() == original
    assert not events.exists() or '"event":"rejected"' not in events.read_text(encoding='utf-8')

    q, _ = fresh_queue('queue-short-note')
    proc = reject(q, 'n' * 100)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert (q / 'pending' / 't1.json').is_file()
    assert json.loads((q / 'pending' / 't1.json').read_text(encoding='utf-8-sig'))['notes'] == ['n' * 100]

    q, _ = fresh_queue('queue-close')
    proc = reject(q, 'n' * 600, '-Close')
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert (q / 'failed' / 't1.json').is_file()

    q, _ = fresh_queue('queue-missing-brief', tmp_path / 'missing.md')
    proc = reject(q, 'n' * 600)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert (q / 'pending' / 't1.json').is_file()

    q, _ = fresh_queue('queue-no-brief-file', None)
    proc = reject(q, 'n' * 600)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert (q / 'pending' / 't1.json').is_file()
    assert json.loads((q / 'pending' / 't1.json').read_text(encoding='utf-8-sig'))['notes'] == ['n' * 600]
