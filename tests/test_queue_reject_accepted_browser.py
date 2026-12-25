"""An accepted piece is rejected only on a browser review receipt whose verdict is reject."""
import json
from pathlib import Path

import pytest
import shutil

from test_queue_reject_behaviour import _invoke, _reject_fixture


def _accepted(tmp_path):
    _reject_fixture(tmp_path, attempts=1, max_attempts=3)
    queue = tmp_path / 'queue'
    for name in ('accepted', 'acceptance', 'browser'):
        (queue / name).mkdir(exist_ok=True)
    (queue / 'done/reject-piece.json').rename(queue / 'accepted/reject-piece.json')
    (queue / 'acceptance/reject-piece.json').write_text(
        json.dumps({'status': 'accepted', 'receipt_sha256': 'a' * 64}), encoding='utf-8')
    return queue


def _receipt(queue, verdict, piece_id='reject-piece'):
    (queue / 'browser/reject-piece.json').write_text(json.dumps({
        'piece_id': piece_id, 'artifact_sha256': 'a' * 64, 'reviewer': 'external-browser',
        'verdict': verdict, 'evidence': ['review.txt']}), encoding='utf-8')


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='PowerShell 7 is required')
@pytest.mark.parametrize('case', ['none', 'accept', 'other-piece'])
def test_accepted_piece_stays_without_a_rejecting_review(tmp_path, case):
    queue = _accepted(tmp_path)
    if case == 'accept':
        _receipt(queue, 'accept')
    if case == 'other-piece':
        _receipt(queue, 'reject', piece_id='someone-else')
    result = _invoke(tmp_path, 'reject', '-Id', 'reject-piece', '-Note', 'wrong list')
    assert result.returncode != 0
    assert 'whose verdict is reject' in result.stdout + result.stderr
    assert (queue / 'accepted/reject-piece.json').exists()
    assert (queue / 'acceptance/reject-piece.json').exists()


@pytest.mark.skipif(shutil.which('pwsh') is None, reason='PowerShell 7 is required')
def test_rejecting_review_sends_the_accepted_piece_back(tmp_path):
    queue = _accepted(tmp_path)
    _receipt(queue, 'reject')
    result = _invoke(tmp_path, 'reject', '-Id', 'reject-piece', '-Note', 'wrong list')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'state=pending' in result.stdout
    piece = json.loads((queue / 'pending/reject-piece.json').read_text(encoding='utf-8-sig'))
    assert piece['notes'][-1] == 'wrong list'
    assert not (queue / 'accepted/reject-piece.json').exists()
    for kind in ('acceptance', 'browser'):
        assert not (queue / kind / 'reject-piece.json').exists()
        assert len(list((queue / kind).glob('reject-piece.json.rejected-*'))) == 1
    events = [json.loads(line) for line in
              (queue / 'events.jsonl').read_text(encoding='utf-8').splitlines()]
    assert [e['event'] for e in events[-2:]] == ['browser-rejected', 'rejected']
