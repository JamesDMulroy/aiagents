import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest


if shutil.which("pwsh") is None:
    pytest.skip("PowerShell 7 is required", allow_module_level=True)

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "bin" / "piece-prompt.ps1"


def build(tmp_path, **values):
    data = tmp_path / "values.json"
    data.write_text(json.dumps(values), encoding="utf-8")
    command = (
        f'. "{SCRIPT}"; $v = Get-Content -Raw "{data}" | ConvertFrom-Json; '
        "New-PiecePrompt -Dir $v.dir -Files $v.files -Check $v.check "
        "-ExecutionProse $v.prose -Brief $v.brief"
    )
    completed = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-Command", command],
        text=True,
        encoding="utf-8",
        capture_output=True,
        timeout=120,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
        check=True,
    )
    return completed.stdout


def sample(tmp_path, dir="D:/work", files=None, check="pytest -q", brief="Brief one"):
    return build(tmp_path, dir=dir, files=files or ["src/a.py", "tests/a.py"],
                 check=check, prose="A fixed execution sentence." * 7, brief=brief)


def test_fixed_prefix_is_shared_and_contains_execution_prose(tmp_path):
    first = sample(tmp_path)
    second = sample(tmp_path, dir="E:/other", files=["lib/x.cs"], check="npm test", brief="Other")
    common = os.path.commonprefix([first, second])
    assert len(common) >= 900
    assert "A fixed execution sentence." * 7 in common


def test_values_appear_only_after_piece_marker(tmp_path):
    result = sample(tmp_path)
    before, after = result.split("THIS PIECE:", 1)
    for value in ["D:/work", "src/a.py", "tests/a.py", "pytest -q", "Brief one"]:
        assert value not in before
        assert value in after


def test_fixed_rules_remain_before_piece_marker(tmp_path):
    before = sample(tmp_path).split("THIS PIECE:", 1)[0]
    for fragment in ["ONE small, fully specified piece", "Do not explore or search",
                     "Never open a visible window", "Do not weaken or skip tests", "at most 3 lines"]:
        assert fragment in before


def test_empty_and_nonempty_check_lines(tmp_path):
    empty = sample(tmp_path, check="").split("THIS PIECE:", 1)[1]
    present = sample(tmp_path, check="python -m pytest").split("THIS PIECE:", 1)[1]
    assert "Check: none (prose piece: write it and stop)." in empty
    assert "Check: python -m pytest" in present


def test_files_are_lines_and_brief_is_last(tmp_path):
    result = sample(tmp_path, brief="  final brief  ")
    assert "Files:\n  - src/a.py\n  - tests/a.py\nCheck:" in result
    assert result.rstrip().endswith("final brief")
