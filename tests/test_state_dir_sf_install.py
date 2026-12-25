import os
import shutil
import subprocess
from pathlib import Path

import pytest

if shutil.which('bash') is None:
    pytest.skip('bash not available', allow_module_level=True)

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / 'bin' / 'sf-install.sh'


def make_spool(base, busy):
    chains = base / 'spool' / 'chains' / 'c1' / 'pieces'
    chains.mkdir(parents=True)
    if busy:
        (chains / 'p1.job').write_text('job\n')
    return base / 'spool'


def run_install(tmp_path, state=None, spool=None):
    src = tmp_path / 'src'
    src.mkdir(exist_ok=True)
    (src / 'sf-a.sh').write_text('#!/bin/sh\necho a\n')
    (tmp_path / 'dst').mkdir(exist_ok=True)
    env = os.environ.copy()
    env.pop('SF_SPOOL', None)
    env.pop('SF_STATE_DIR', None)
    env.update(SF_INSTALL_SRC=str(src), SF_INSTALL_DIR=str(tmp_path / 'dst'),
               SF_INSTALL_NAMES='sf-a', SF_INSTALL_PREFIX='')
    if state is not None:
        env['SF_STATE_DIR'] = str(state)
    if spool is not None:
        env['SF_SPOOL'] = str(spool)
    return subprocess.run(['bash', str(SCRIPT), '--dry-run'], cwd=tmp_path, env=env,
                          capture_output=True, text=True, timeout=60)


def test_state_dir_gives_the_spool_default(tmp_path):
    state = tmp_path / 'state'
    make_spool(state, busy=True)
    res = run_install(tmp_path, state=state)
    assert res.returncode == 0, res.stderr
    assert 'busy' in res.stdout.splitlines()
    quiet = tmp_path / 'quiet'
    make_spool(quiet, busy=False)
    res = run_install(tmp_path, state=quiet)
    assert 'busy' not in res.stdout.splitlines()


def test_own_setting_wins_over_state_dir(tmp_path):
    state = tmp_path / 'state'
    make_spool(state, busy=True)
    quiet = make_spool(tmp_path / 'own', busy=False)
    res = run_install(tmp_path, state=state, spool=quiet)
    assert res.returncode == 0, res.stderr
    assert 'busy' not in res.stdout.splitlines()
    busy = make_spool(tmp_path / 'own2', busy=True)
    quiet_state = tmp_path / 'state2'
    make_spool(quiet_state, busy=False)
    res = run_install(tmp_path, state=quiet_state, spool=busy)
    assert 'busy' in res.stdout.splitlines()


def test_header_comment_names_state_dir():
    head = SCRIPT.read_text().split('set -euo pipefail')[0]
    assert 'SF_STATE_DIR' in head
