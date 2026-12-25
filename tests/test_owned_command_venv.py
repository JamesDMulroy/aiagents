"""The owned-command guard accepts its real caller when Python runs from a virtual environment."""
import ctypes
import subprocess
import sys
from ctypes import wintypes
from pathlib import Path

import pytest

pytestmark = pytest.mark.skipif(sys.platform != "win32", reason="Windows job objects")
BROKER = Path(__file__).resolve().parents[1] / "bin" / "owned-command.py"
HIDDEN = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def _my_start_time() -> int:
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.GetCurrentProcess.restype = wintypes.HANDLE
    kernel.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.c_void_p] * 4
    times = (ctypes.c_uint64 * 4)()
    assert kernel.GetProcessTimes(kernel.GetCurrentProcess(), *(ctypes.byref(times, 8 * i) for i in range(4)))
    return times[0]


def _run(python, started, *command):
    return subprocess.run([str(python), "-I", str(BROKER), str(started), *command],
                          capture_output=True, text=True, timeout=120, creationflags=HIDDEN)


@pytest.fixture(scope="module")
def venv_python(tmp_path_factory):
    home = tmp_path_factory.mktemp("venv")
    base = getattr(sys, "_base_executable", sys.executable)
    subprocess.run([base, "-m", "venv", "--without-pip", str(home)], check=True, timeout=300, creationflags=HIDDEN)
    return home / "Scripts" / "python.exe"


def test_runs_from_a_virtual_environment(venv_python):
    done = _run(venv_python, _my_start_time(), sys.executable, "-c", "print('ran')")
    assert done.returncode == 0, done.stderr
    assert done.stdout.strip() == "ran"


def test_passes_the_exit_code_from_a_virtual_environment(venv_python):
    assert _run(venv_python, _my_start_time(), sys.executable, "-c", "raise SystemExit(7)").returncode == 7


def test_a_wrong_start_time_is_still_refused(venv_python):
    for python in (venv_python, sys.executable):
        done = _run(python, _my_start_time() + 1, sys.executable, "-c", "print('ran')")
        assert done.returncode == 125 and "ran" not in done.stdout


def test_still_runs_without_a_virtual_environment():
    base = getattr(sys, "_base_executable", sys.executable)
    assert _run(base, _my_start_time(), base, "-c", "print('ran')").stdout.strip() == "ran"
