"""Review identities bind real Git state without changing the worktree or index."""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

ROOT = Path(__file__).resolve().parents[1]


def git(repo, *args):
    p = subprocess.run([shutil.which('git'), '-C', str(repo), *args],
                       capture_output=True, check=True,
                       creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    return p.stdout.decode('utf-8').strip()


@pytest.fixture
def repo(tmp_path):
    git(tmp_path, 'init', '-b', 'main')
    git(tmp_path, 'config', 'user.name', 'Fixture')
    git(tmp_path, 'config', 'user.email', 'fixture@example.invalid')
    (tmp_path / 'chosen.txt').write_text('original', encoding='utf-8')
    (tmp_path / 'other.txt').write_text('other', encoding='utf-8')
    git(tmp_path, 'add', '.')
    git(tmp_path, 'commit', '-m', 'fixture')
    return tmp_path


@pytest.fixture
def snapshot():
    source = ROOT / 'bin/review-state.py'
    assert source.exists(), 'Missing review identity helper'
    spec = importlib.util.spec_from_file_location('review_state', source)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.snapshot


def test_stable_deterministic_read_only_identity(repo, snapshot):
    before = git(repo, 'status', '--porcelain=v1')
    a = snapshot(repo, ['chosen.txt', 'other.txt'])
    b = snapshot(repo, ['other.txt', 'chosen.txt', 'chosen.txt'])
    assert a == b
    assert a['head'] == git(repo, 'rev-parse', 'HEAD')
    assert a['branch'] == 'main'
    assert a['files']['chosen.txt']['kind'] == 'file'
    assert len(a['files']['chosen.txt']['sha256']) == 64
    assert git(repo, 'status', '--porcelain=v1') == before


@pytest.mark.parametrize('change', ['content', 'delete', 'index', 'commit'])
def test_detects_changes_since_review(repo, snapshot, change):
    a = snapshot(repo, ['chosen.txt'])
    if change == 'content':
        (repo / 'chosen.txt').write_text('changed', encoding='utf-8')
    elif change == 'delete':
        (repo / 'chosen.txt').unlink()
    elif change == 'index':
        (repo / 'other.txt').write_text('staged unrelated change', encoding='utf-8')
        git(repo, 'add', 'other.txt')
    else:
        git(repo, 'commit', '--allow-empty', '-m', 'advance')
    assert snapshot(repo, ['chosen.txt']) != a


def test_binds_untracked_and_deleted_files(repo, snapshot):
    (repo / 'new file.txt').write_bytes(b'\x00\xffbinary')
    (repo / 'chosen.txt').unlink()
    a = snapshot(repo, ['new file.txt', 'chosen.txt'])
    assert a['files']['chosen.txt']['kind'] == 'missing'
    assert a['files']['new file.txt']['kind'] == 'file'
    (repo / 'new file.txt').write_bytes(b'other')
    assert snapshot(repo, ['new file.txt', 'chosen.txt']) != a


@pytest.mark.parametrize('path', ['../outside.txt', '.', 'sub/../chosen.txt'])
def test_refuses_ambiguous_or_outside_paths(repo, snapshot, path):
    with pytest.raises(ValueError):
        snapshot(repo, [path])


def test_detached_head_is_explicit(repo, snapshot):
    git(repo, 'checkout', '--detach')
    assert snapshot(repo, ['chosen.txt'])['branch'] is None


def test_refuses_non_repository(tmp_path, snapshot):
    with pytest.raises((ValueError, RuntimeError)):
        snapshot(tmp_path, ['file.txt'])


def test_refuses_directory_and_absolute_path(repo, snapshot):
    (repo / 'folder').mkdir()
    for path in ['folder', str(repo / 'chosen.txt')]:
        with pytest.raises(ValueError):
            snapshot(repo, [path])


def test_branch_lookup_error_is_not_detached_head(repo, snapshot, monkeypatch):
    original = subprocess.run

    def fail_branch(args, **kwargs):
        if 'symbolic-ref' in args:
            return subprocess.CompletedProcess(args, 128, b'', b'fatal: fixture read error')
        return original(args, **kwargs)

    monkeypatch.setattr(subprocess, 'run', fail_branch)
    with pytest.raises(RuntimeError, match='fixture read error'):
        snapshot(repo, ['chosen.txt'])


def test_symlink_identity_and_parent_escape(repo, snapshot):
    outside = repo.parent / (repo.name + '-outside')
    outside.mkdir()
    (outside / 'secret.txt').write_text('must not read', encoding='utf-8')
    link = repo / 'outside-link'
    try:
        link.symlink_to(outside, target_is_directory=True)
    except OSError as exc:
        if os.name == 'nt' and getattr(exc, 'winerror', None) == 1314:
            pytest.skip('Windows account lacks symlink creation privilege')
        raise
    assert snapshot(repo, ['outside-link'])['files']['outside-link']['kind'] == 'symlink'
    with pytest.raises(ValueError):
        snapshot(repo, ['outside-link/secret.txt'])


@pytest.mark.skipif(os.name == 'nt', reason='Windows chmod does not model Git POSIX executable bits')
def test_unstaged_executable_bit_changes_identity(repo, snapshot):
    a = snapshot(repo, ['chosen.txt'])
    target = repo / 'chosen.txt'
    target.chmod(target.stat().st_mode | 0o111)
    assert snapshot(repo, ['chosen.txt']) != a


def run_cli(repo, files_json):
    return subprocess.run([sys.executable, str(ROOT / 'bin/review-state.py'),
                           '--repo', str(repo), '--files-json', files_json],
                          capture_output=True, text=True,
                          creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))


def test_cli_returns_same_identity_and_treats_names_as_data(repo, snapshot):
    name = 'semi; dollar$.txt'
    (repo / name).write_text('safe literal name', encoding='utf-8')
    p = run_cli(repo, json.dumps(['chosen.txt', name]))
    assert p.returncode == 0, p.stderr
    assert json.loads(p.stdout) == snapshot(repo, ['chosen.txt', name])


@pytest.mark.parametrize('value', ['not-json', '"chosen.txt"', '{"path":"chosen.txt"}'])
def test_cli_rejects_invalid_file_list(repo, value):
    p = run_cli(repo, value)
    assert p.returncode != 0
    assert p.stderr.strip()
    assert not p.stdout.strip()


@pytest.mark.skipif(os.name != 'nt', reason='Windows junction behavior')
@pytest.mark.parametrize('legacy_path', [False, True])
def test_refuses_windows_junction_parent_escape(repo, snapshot, monkeypatch, legacy_path):
    if legacy_path:
        monkeypatch.setattr(Path, 'is_junction', None)
    outside = repo.parent / (repo.name + '-junction-target')
    outside.mkdir()
    (outside / 'secret.txt').write_text('must not read', encoding='utf-8')
    junction = repo / 'junction'
    p = subprocess.run(['cmd.exe', '/d', '/c', 'mklink', '/J', str(junction), str(outside)],
                       capture_output=True, text=True, creationflags=subprocess.CREATE_NO_WINDOW)
    assert p.returncode == 0, p.stdout + p.stderr
    try:
        with pytest.raises(ValueError):
            snapshot(repo, ['junction/secret.txt'])
    finally:
        junction.rmdir()
    assert (outside / 'secret.txt').read_text(encoding='utf-8') == 'must not read'


@pytest.mark.skipif(os.name != 'nt', reason='Windows older-Path fallback')
def test_legacy_junction_detection_keeps_deleted_file_identity(repo, snapshot, monkeypatch):
    monkeypatch.setattr(Path, 'is_junction', None)
    (repo / 'chosen.txt').unlink()
    assert snapshot(repo, ['chosen.txt'])['files']['chosen.txt']['kind'] == 'missing'
