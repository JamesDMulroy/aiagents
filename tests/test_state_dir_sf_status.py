import os
import shutil
import subprocess
from pathlib import Path

import pytest

if shutil.which("bash") is None:
    pytest.skip("bash is not available", allow_module_level=True)

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "bin" / "sf-status.sh"


def make_spool(base, chain):
    pieces = base / "spool" / "chains" / chain / "pieces"
    pieces.mkdir(parents=True)
    (pieces / "001-a.job").write_text("ITEM=X1\n")
    return base / "spool"


def run_status(tmp_path, **settings):
    env = os.environ.copy()
    env.pop("SF_SPOOL", None)
    env.pop("SF_STATE_DIR", None)
    env.update(settings)
    return subprocess.run(
        ["bash", str(SCRIPT)],
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
    )


def test_state_dir_sets_default_spool(tmp_path):
    make_spool(tmp_path / "state", "fromstate")
    result = run_status(tmp_path, SF_STATE_DIR=str(tmp_path / "state"))
    assert "fromstate" in result.stdout
    assert "spool folder not found" not in result.stderr


def test_own_setting_wins_over_state_dir(tmp_path):
    make_spool(tmp_path / "state", "fromstate")
    own = make_spool(tmp_path / "own", "fromown")
    result = run_status(tmp_path, SF_STATE_DIR=str(tmp_path / "state"), SF_SPOOL=str(own))
    assert "fromown" in result.stdout
    assert "fromstate" not in result.stdout


def test_header_comment_names_state_dir():
    header = []
    for line in SCRIPT.read_text().splitlines():
        if not line.startswith("#"):
            break
        header.append(line)
    assert "SF_STATE_DIR" in "\n".join(header)
