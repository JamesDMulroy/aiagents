"""Contract tests for the kernel-held fleet lock."""

import importlib.util
from pathlib import Path
import subprocess
import sys

import pytest


ROOT = Path(__file__).resolve().parents[1]
LOCK_MODULE = ROOT / "bin" / "fleet-lock.py"
CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)


@pytest.fixture
def fleet_lock():
    """Load lazily so these contract tests collect before the module exists."""
    spec = importlib.util.spec_from_file_location("fleet_lock", LOCK_MODULE)
    if spec is None or spec.loader is None:
        raise ImportError("cannot load fleet lock module")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.fleet_lock


def _child_code(body):
    return (
        "import importlib.util,os,sys\n"
        "spec=importlib.util.spec_from_file_location('fleet_lock',sys.argv[1])\n"
        "module=importlib.util.module_from_spec(spec)\n"
        "spec.loader.exec_module(module)\n"
        + body
    )


def _popen(code, lock_path):
    return subprocess.Popen(
        [sys.executable, "-c", _child_code(code), str(LOCK_MODULE), str(lock_path)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        creationflags=CREATE_NO_WINDOW,
    )


def _finish(process, *, input_text=None):
    stdout, stderr = process.communicate(input_text)
    assert process.returncode == 0, stderr
    return stdout


def test_lock_is_exclusive_non_reentrant_and_file_persists(fleet_lock, tmp_path):
    path = tmp_path / "fleet.lock"
    with fleet_lock(path) as acquired:
        assert acquired is True
        with fleet_lock(path) as nested:
            assert nested is False
    assert path.exists()
    with fleet_lock(path) as acquired_again:
        assert acquired_again is True
    assert path.exists()


def test_lock_releases_after_normal_and_exception_exit(fleet_lock, tmp_path):
    path = tmp_path / "fleet.lock"
    with fleet_lock(path) as acquired:
        assert acquired is True
    with fleet_lock(path) as acquired_again:
        assert acquired_again is True

    with pytest.raises(RuntimeError, match="sentinel"):
        with fleet_lock(path) as acquired:
            assert acquired is True
            raise RuntimeError("sentinel")
    with fleet_lock(path) as acquired_after_error:
        assert acquired_after_error is True


def test_other_process_cannot_own_lock_until_first_owner_exits(fleet_lock, tmp_path):
    path = tmp_path / "fleet.lock"
    owner = _popen(
        "with module.fleet_lock(sys.argv[2]) as acquired:\n"
        " print('owner-ready' if acquired else 'owner-denied',flush=True)\n"
        " sys.stdin.readline()\n",
        path,
    )
    contender = None
    try:
        assert owner.stdout.readline().strip() == "owner-ready"
        contender = _popen(
            "with module.fleet_lock(sys.argv[2]) as acquired:\n"
            " print('contender-acquired' if acquired else 'contender-denied',flush=True)\n",
            path,
        )
        contender_out, contender_err = contender.communicate()
        assert contender.returncode == 0, contender_err
        assert contender_out.strip() == "contender-denied"
        owner_out = _finish(owner, input_text="release\n")
        assert owner_out == ""
        with fleet_lock(path) as acquired_after_exit:
            assert acquired_after_exit is True
    finally:
        for process in (contender, owner):
            if process is not None and process.poll() is None:
                process.kill()
                process.communicate()


def test_operating_system_releases_lock_after_owner_crashes(fleet_lock, tmp_path):
    path = tmp_path / "fleet.lock"
    crashed = _popen(
        "with module.fleet_lock(sys.argv[2]) as acquired:\n"
        " print('crash-owner-ready' if acquired else 'crash-owner-denied',flush=True)\n"
        " os._exit(23)\n",
        path,
    )
    try:
        assert crashed.stdout.readline().strip() == "crash-owner-ready"
        assert crashed.wait() == 23
        # Drain both redirected streams after the process is reaped.
        crashed.communicate()
    finally:
        if crashed.poll() is None:
            crashed.kill()
            crashed.communicate()

    with fleet_lock(path) as acquired_after_crash:
        assert acquired_after_crash is True
