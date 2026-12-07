import shutil
import subprocess
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "bin" / "sf-status.sh"


def _text():
    return SCRIPT.read_text()


def test_default_is_120():
    assert "SF_REASON_MAX:-120" in _text()


def test_cut_not_hardwired():
    text = _text()
    assert "reason:0:120" not in text
    assert "reason:0:REASON_MAX" in text


def test_header_mentions_setting():
    lines = _text().splitlines()
    assert any(
        l.startswith("#") and "SF_REASON_MAX" in l and "default 120" in l
        for l in lines
    )


def test_reason_max_assigned_after_stall():
    lines = _text().splitlines()
    stall = [i for i, l in enumerate(lines) if "STALL=" in l]
    rmax = [i for i, l in enumerate(lines) if "REASON_MAX=" in l]
    assert stall and rmax
    assert rmax[0] > stall[0]


def test_bash_syntax():
    bash = shutil.which("bash")
    if bash is None:
        return
    r = subprocess.run([bash, "-n", str(SCRIPT)], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
