"""Actual Windows process/argv regressions for the native launch boundaries; covers: 0.P17."""
import os
from pathlib import Path
import shutil
import subprocess

import pytest


ROOT = Path(__file__).resolve().parents[1]
pytestmark = pytest.mark.skipif(os.name != "nt", reason="Windows process creation contract")


@pytest.mark.parametrize("script,source", [
    ("piece-dirty-hidden.ps1", "piece.ps1"),
    ("codex-hidden.ps1", "codex-launch.ps1"),
])
def test_hidden_native_boundary(script, source, tmp_path):
    pwsh = shutil.which("pwsh.exe")
    assert pwsh, "PowerShell 7 is required for Windows launch regression tests"
    candidate = tmp_path / "candidate.ps1"
    candidate.write_bytes((ROOT / "bin" / source).read_bytes())
    result = subprocess.run(
        [pwsh, "-NoProfile", "-NonInteractive", "-File",
         str(ROOT / "tests" / "fixtures" / script), "-Source", str(candidate)],
        capture_output=True, text=True, encoding="utf-8", errors="replace",
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "PASS:" in result.stdout, result.stdout + result.stderr
    if script == "codex-hidden.ps1":
        assert "NATIVE_STDOUT" in result.stdout
        assert "NATIVE_STDERR" in result.stderr
