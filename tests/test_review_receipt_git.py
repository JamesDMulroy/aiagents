"""Recompute stored review identity using only the trusted sibling helper."""
import hashlib
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess

import pytest

ROOT = Path(__file__).resolve().parents[1]


def module(path, name):
    assert path.is_file(), f'{path.name} is not implemented'
    spec = importlib.util.spec_from_file_location(name, path)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


@pytest.fixture
def reviewed(tmp_path):
    project = tmp_path / 'project'
    project.mkdir()

    def git(*args):
        p = subprocess.run([shutil.which('git'), '-C', str(project), *args], capture_output=True,
            creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        assert p.returncode == 0, p.stderr
        return p.stdout

    git('init', '-b', 'main'); git('config', 'user.name', 'Fixture'); git('config', 'user.email', 'fixture@example.invalid')
    (project / 'nested').mkdir()
    source = project / 'nested/source.txt'; source.write_text('reviewed source')
    other = project / 'other.txt'; other.write_text('unrelated')
    git('add', '.'); git('commit', '-m', 'fixture')
    bin_dir = tmp_path / 'bin'; bin_dir.mkdir()
    helper = bin_dir / 'review-state.py'; shutil.copy2(ROOT / 'bin/review-state.py', helper)
    candidate = ROOT / 'bin/review-receipt-git.py'
    assert candidate.is_file(), 'review-receipt-git.py is not implemented'
    shutil.copy2(candidate, bin_dir / candidate.name)
    validator = module(bin_dir / candidate.name, 'receipt_git')
    state = module(helper, 'snapshot_fixture').snapshot(project, ['nested/source.txt'])
    producer = {'dir': str(project), 'files': ['nested\\source.txt']}
    receipt = {'git_repo': str(project), 'review_state_script': str(helper),
        'review_state_sha256': hashlib.sha256(helper.read_bytes()).hexdigest(), 'reviewed_git': state}
    return locals()


def test_exact_git_identity_is_read_only(reviewed):
    b = reviewed
    before = {str(p): p.read_bytes() for p in b['project'].rglob('*') if p.is_file()}
    assert b['validator'].validate_git(b['receipt'], b['producer']) == b['state']
    assert before == {str(p): p.read_bytes() for p in b['project'].rglob('*') if p.is_file()}


@pytest.mark.parametrize('mutation', ['head', 'branch', 'index', 'source', 'delete', 'selected',
    'repo', 'helper_path', 'helper_bytes', 'helper_hash', 'traversal', 'missing_state', 'null_git'])
def test_changed_git_identity_fails_closed(reviewed, mutation):
    b = reviewed; r = b['receipt']; p = b['producer']
    if mutation == 'head': b['git']('commit', '--allow-empty', '-m', 'advance')
    elif mutation == 'branch': b['git']('checkout', '-b', 'other')
    elif mutation == 'index': b['other'].write_text('staged'); b['git']('add', 'other.txt')
    elif mutation == 'source': b['source'].write_text('changed')
    elif mutation == 'delete': b['source'].unlink()
    elif mutation == 'selected': p['files'] = ['other.txt']
    elif mutation == 'repo': p['dir'] = str(b['tmp_path'])
    elif mutation == 'helper_path':
        fake = b['tmp_path'] / 'foreign.py'; fake.write_text("raise RuntimeError('MUST NEVER EXECUTE FOREIGN HELPER')")
        r['review_state_script'] = str(fake); r['review_state_sha256'] = hashlib.sha256(fake.read_bytes()).hexdigest()
    elif mutation == 'helper_bytes': b['helper'].write_text("raise RuntimeError('MUST NEVER EXECUTE CHANGED HELPER')")
    elif mutation == 'helper_hash': r['review_state_sha256'] = '0' * 64
    elif mutation == 'traversal': p['files'] = ['../outside']
    elif mutation == 'missing_state': del r['reviewed_git']
    elif mutation == 'null_git':
        for key in r: r[key] = None
    with pytest.raises(b['validator'].ReceiptGitError):
        b['validator'].validate_git(r, p)


def test_non_git_explicitly_allowed_only_outside_publication(reviewed):
    b = reviewed
    (b['project'] / '.git').rename(b['project'] / '.git-fixture')
    receipt = {key: None for key in b['receipt']}
    assert b['validator'].validate_git(receipt, b['producer'], require_git=False) is None
    with pytest.raises(b['validator'].ReceiptGitError):
        b['validator'].validate_git(receipt, b['producer'])
    receipt['review_state_script'] = str(b['helper'])
    with pytest.raises(b['validator'].ReceiptGitError):
        b['validator'].validate_git(receipt, b['producer'], require_git=False)


def test_non_git_missing_fields_are_not_explicit_null(reviewed):
    b = reviewed
    (b['project'] / '.git').rename(b['project'] / '.git-fixture')
    with pytest.raises(b['validator'].ReceiptGitError):
        b['validator'].validate_git({}, b['producer'], require_git=False)
