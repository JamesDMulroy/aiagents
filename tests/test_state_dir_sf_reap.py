"""bin/sf-reap.sh takes its default spool folder from SF_STATE_DIR."""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

if shutil.which("bash") is None:
    pytest.skip("bash is not available", allow_module_level=True)

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "sf-reap.sh"


def run_reap(tmp_path, set_env):
    cmds = tmp_path / "reap.cmds"
    cmds.write_text("# nothing to run\n")
    env = os.environ.copy()
    env.pop("SF_SPOOL", None)
    env.pop("SF_STATE_DIR", None)
    env["SF_REAP_FILE"] = str(cmds)
    env.update(set_env)
    return subprocess.run(
        ["bash", str(SCRIPT)],
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )


def test_state_dir_gives_default_spool(tmp_path):
    state = tmp_path / "state"
    res = run_reap(tmp_path, {"SF_STATE_DIR": str(state)})
    assert res.returncode == 0, res.stderr
    reap = state / "spool" / "plan" / "REAP"
    assert reap.read_text() == res.stdout


def test_own_setting_wins_over_state_dir(tmp_path):
    state = tmp_path / "state"
    spool = tmp_path / "own-spool"
    res = run_reap(tmp_path, {"SF_STATE_DIR": str(state), "SF_SPOOL": str(spool)})
    assert res.returncode == 0, res.stderr
    assert (spool / "plan" / "REAP").read_text() == res.stdout
    assert not state.exists()


def test_header_comment_names_state_dir():
    header = []
    for line in SCRIPT.read_text().splitlines():
        if not line.startswith("#"):
            break
        header.append(line)
    assert "SF_STATE_DIR" in "\n".join(header)
