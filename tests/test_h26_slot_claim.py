"""A stale slot must never take a different worker's claim or unlock it."""
import json
import os
import socket
import subprocess
import uuid
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / 'bin/queue.ps1'


def call(root, action, *args, check=True):
    return subprocess.run(
        ['pwsh', '-NoProfile', '-NonInteractive', '-File', str(SCRIPT),
         action, '-Queue', str(root/'queue'), *args],
        env=dict(os.environ, LOCALAPPDATA=str(root)), capture_output=True, text=True,
        creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0), timeout=90, check=check)


def setup(root):
    (root/'AIAgents').mkdir()
    (root/'AIAgents/routing.json').write_text('{"qc":{"to":[]}}')
    call(root, 'status')
    q = root/'queue'
    slot = dict(pid=99999999, slot='worker', host=socket.gethostname().split('.')[0],
                processStartedUtc='2026-01-01T00:00:00Z', launchToken=str(uuid.uuid4()),
                piece='p', state='running', since='2026-01-01T00:00:01Z')
    (q/'slots/worker.json').write_text(json.dumps(slot))
    (q/'locks/repo.lock').touch()
    return q, slot


@pytest.mark.parametrize('case', ['mismatch', 'missing', 'foreign', 'match', 'lost-slot'])
def test_recover_only_matching_claim(tmp_path, case):
    q, slot = setup(tmp_path)
    owner = {key: slot[key] for key in ('slot','host','pid','processStartedUtc','launchToken')}
    if case == 'mismatch':
        owner['launchToken'] = str(uuid.uuid4())
    if case == 'foreign':
        owner['host'] = 'foreign-host'
    record = dict(id='p', itemId='H26', lock='repo', history=[], files=[])
    if case != 'missing':
        record['claimOwner'] = owner
    claim = q/'running/p.json'
    claim.write_text(json.dumps(record))
    if case == 'lost-slot':
        (q/'slots/worker.json').unlink()
        os.utime(claim, (100, 100))
    before = claim.read_bytes()
    result = call(tmp_path, 'watch', '-Once', '-LowWater', '0', '-OrphanGraceSeconds', '0')
    signal = json.loads(result.stdout)
    if case == 'match':
        assert (q/'pending/p.json').read_bytes() == before
        assert not (q/'locks/repo.lock').exists()
        assert signal['dead'] == ['worker']
    else:
        assert claim.read_bytes() == before and (q/'locks/repo.lock').exists()
        assert 'p' in signal['uncertain']


def test_start_does_not_erase_unrecovered_claim(tmp_path):
    q, _ = setup(tmp_path)
    receipt = q/'slots/worker.json'
    before = receipt.read_bytes()
    result = call(tmp_path, 'work', '-Slot', 'worker', check=False)
    assert result.returncode != 0 and receipt.read_bytes() == before


def test_two_watchers_recover_one_launch_once(tmp_path):
    from concurrent.futures import ThreadPoolExecutor
    q, slot = setup(tmp_path)
    record = dict(id='p', itemId='H26', lock='repo', history=[], files=[], claimOwner=slot)
    claim = q/'running/p.json'
    claim.write_text(json.dumps(record))
    with ThreadPoolExecutor(max_workers=2) as pool:
        pending = [pool.submit(call, tmp_path, 'watch', '-Once', '-LowWater', '0')
                   for _ in range(2)]
        signals = [json.loads(f.result().stdout) for f in pending]
    assert sum(len(s['dead']) for s in signals) == 1
    assert not claim.exists()
    assert json.loads((q/'pending/p.json').read_text()) == record
    events = [json.loads(l) for l in (q/'events.jsonl').read_text(encoding='utf-8-sig').splitlines()]
    assert sum(e['event']=='recovered' for e in events) == 1
    assert sum(e['event']=='slot-dead' for e in events) == 1


def test_busy_slot_lease_prevents_dead_recovery(tmp_path):
    q, slot = setup(tmp_path)
    claim = q/'running/p.json'
    claim.write_text(json.dumps(dict(id='p', itemId='H26', lock='repo', history=[], claimOwner=slot)))
    # Hold an exclusive kernel lease, independent of the stale process metadata.
    command = r"""
$lease = [IO.File]::Open($env:LEASE_PATH,'OpenOrCreate','ReadWrite','None')
try {
    & pwsh -NoProfile -NonInteractive -File $env:SOURCE watch -Queue $env:FIXTURE_QUEUE -Once -LowWater 0
    if ($LASTEXITCODE) {exit $LASTEXITCODE}
} finally { $lease.Dispose() }
"""
    result = subprocess.run(['pwsh','-NoProfile','-NonInteractive','-Command',command],
        env=dict(os.environ, LOCALAPPDATA=str(tmp_path), FIXTURE_QUEUE=str(q),
                 LEASE_PATH=str(q/'slots/worker.lease'), SOURCE=str(SCRIPT)),
        creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0), timeout=90,
        capture_output=True, text=True, check=True)
    assert not json.loads(result.stdout)['dead']
    assert claim.exists() and (q/'locks/repo.lock').exists()
