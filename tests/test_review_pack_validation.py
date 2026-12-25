"""Reproduce complete queue evidence without moving accepted records."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture
def packed(tmp_path, monkeypatch):
    monkeypatch.setenv('LOCALAPPDATA', str(tmp_path / 'local'))
    project = tmp_path / 'project'; project.mkdir()
    source = project / 'source.txt'; source.write_text('reviewed source\n')
    brief = tmp_path / 'brief.md'; brief.write_text('Complete brief\n')
    log = tmp_path / 'production.log'; log.write_text('Actual check passed\n')
    queue = tmp_path / 'queue'; (queue / 'done').mkdir(parents=True)
    record = queue / 'done/piece.json'
    record.write_text(json.dumps({'id': 'piece', 'dir': str(project), 'files': ['source.txt'],
        'briefFile': str(brief), 'check': 'fixture check', 'seq': 1, 'attempts': 1,
        'history': [{'to': 'fixture', 'model': 'fixture', 'rc': 0, 'log': str(log)}]}))
    bin_dir = tmp_path / 'bin'; bin_dir.mkdir()
    queue_script = bin_dir / 'queue.ps1'; shutil.copy2(ROOT / 'bin/queue.ps1', queue_script)
    shutil.copy2(ROOT / 'bin/placement.ps1', bin_dir / 'placement.ps1')
    pwsh = shutil.which('pwsh')
    result = subprocess.run([pwsh, '-NoProfile', '-NonInteractive', '-File', str(queue_script),
        'pack', '-Full', '-Queue', str(queue), '-Id', 'piece'], capture_output=True,
        creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    assert result.returncode == 0 and not result.stderr, result.stderr
    pack = result.stdout.decode('utf-8').strip(); assert 'Complete brief' in pack and 'reviewed source' in pack
    receipt = {'pack_sha256': hashlib.sha256(pack.encode('utf-8')).hexdigest()}
    target = ROOT / 'bin/review-pack.py'; assert target.exists(), 'review-pack.py is not implemented'
    shutil.copy2(target, bin_dir / target.name)
    spec = importlib.util.spec_from_file_location('review_pack_fixture', bin_dir / target.name)
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return locals()


@pytest.mark.parametrize('state', ['done', 'accepted'])
def test_full_pack_matches_without_record_mutation(packed, state):
    b = packed
    if state == 'accepted': b['record'].rename(b['queue'] / 'accepted/piece.json')
    original = (b['queue'] / state / 'piece.json').read_bytes()
    assert b['module'].validate_pack(b['queue'], 'piece', b['receipt'], state=state) == b['receipt']['pack_sha256']
    assert (b['queue'] / state / 'piece.json').read_bytes() == original
    assert not (b['queue'] / ('done' if state == 'accepted' else 'accepted') / 'piece.json').exists()


@pytest.mark.parametrize('mutation', ['brief', 'log', 'source', 'record', 'stderr', 'failure', 'empty', 'digest'])
def test_changed_pack_or_failed_regeneration_is_rejected(packed, mutation):
    b = packed
    if mutation in ['brief', 'log', 'source']:
        with b[mutation].open('a') as stream: stream.write('changed evidence')
    elif mutation == 'record':
        data = json.loads(b['record'].read_text()); data['check'] = 'different check'; b['record'].write_text(json.dumps(data))
    elif mutation == 'stderr': b['queue_script'].write_text("[Console]::Error.WriteLine('failure'); 'complete pack'")
    elif mutation == 'failure': b['queue_script'].write_text("'complete pack'; exit 5")
    elif mutation == 'empty': b['queue_script'].write_text('exit 0')
    elif mutation == 'digest': b['receipt']['pack_sha256'] = '0' * 64
    with pytest.raises(b['module'].ReviewPackError):
        b['module'].validate_pack(b['queue'], 'piece', b['receipt'])


def test_pack_launch_is_hidden_and_literal(packed, monkeypatch):
    b = packed; calls = []; original = subprocess.run
    def tracked(args, **kwargs):
        calls.append((args, kwargs))
        return original(args, **kwargs)
    monkeypatch.setattr(subprocess, 'run', tracked)
    b['module'].validate_pack(b['queue'], 'piece', b['receipt'], pwsh_executable=b['pwsh'])
    assert len(calls) == 1
    args, options = calls[0]
    assert isinstance(args, list) and '-NoProfile' in args and '-NonInteractive' in args
    assert '-Full' in args and args[args.index('-PackState') + 1] == 'done'
    assert not options.get('shell')
    if os.name == 'nt': assert options['creationflags'] & subprocess.CREATE_NO_WINDOW


@pytest.mark.parametrize('ident,state', [('../piece', 'done'), ('piece', 'running')])
def test_invalid_selection_rejected_before_launch(packed, monkeypatch, ident, state):
    b = packed
    def forbidden(*args, **kwargs): raise AssertionError('Invalid selection must not launch')
    monkeypatch.setattr(subprocess, 'run', forbidden)
    with pytest.raises(b['module'].ReviewPackError):
        b['module'].validate_pack(b['queue'], ident, b['receipt'], state=state)


@pytest.mark.parametrize('exit_code', [0, 5])
def test_command_failure_retains_complete_diagnostics(packed, exit_code):
    b = packed
    b['queue_script'].write_text("[Console]::Error.Write('diagnostic detail'); [Console]::Out.Write('incomplete output'); exit " + str(exit_code))
    with pytest.raises(b['module'].ReviewPackError) as caught:
        b['module'].validate_pack(b['queue'], 'piece', b['receipt'])
    assert caught.value.returncode == exit_code
    assert caught.value.stdout == b'incomplete output'
    assert caught.value.stderr == b'diagnostic detail'
