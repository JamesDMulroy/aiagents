"""Accepted work retains the same regenerable full review evidence."""
import json
import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def test_full_pack_can_be_regenerated_after_acceptance(tmp_path):
    project = tmp_path / 'project'
    project.mkdir()
    (project / 'source.txt').write_text('reviewed source\n', encoding='utf-8')
    brief = tmp_path / 'brief.md'
    brief.write_text('Exact production brief\n', encoding='utf-8')
    log = tmp_path / 'production.log'
    log.write_text('5 tests passed\n', encoding='utf-8')
    queue = tmp_path / 'queue'
    (queue / 'done').mkdir(parents=True)
    record = queue / 'done/piece.json'
    record.write_text(json.dumps({'id': 'piece', 'dir': str(project),
        'files': ['source.txt'], 'briefFile': str(brief), 'check': 'fixture check',
        'seq': 1, 'attempts': 1, 'history': [{'to': 'fixture', 'model': 'fixture',
        'rc': 0, 'log': str(log)}]}), encoding='utf-8')

    def pack(*extra):
        result = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive',
            '-File', str(ROOT / 'bin/queue.ps1'), 'pack', '-Queue', str(queue),
            '-Id', 'piece', '-Full', *extra], capture_output=True, text=True,
            env={**os.environ, 'LOCALAPPDATA': str(tmp_path / 'local')},
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        assert result.returncode == 0, result.stdout + result.stderr
        return result.stdout.strip()

    before = pack()
    assert 'Exact production brief' in before and 'reviewed source' in before
    original_record = record.read_bytes()
    destination = queue / 'accepted/piece.json'
    record.rename(destination)
    assert pack() == '', 'Default pack must retain its done-only behavior'
    assert pack('-PackState', 'accepted') == before
    assert destination.read_bytes() == original_record
    assert not record.exists(), 'Evidence regeneration must not move the accepted record'


def test_pack_rejects_unsupported_state(tmp_path):
    result = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive',
        '-File', str(ROOT / 'bin/queue.ps1'), 'pack', '-Queue', str(tmp_path / 'queue'),
        '-PackState', 'running'], capture_output=True, text=True,
        env={**os.environ, 'LOCALAPPDATA': str(tmp_path / 'local')},
        creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    assert result.returncode != 0
