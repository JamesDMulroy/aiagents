import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "bin" / "piece.ps1"
PWSH = shutil.which("pwsh")
pytestmark = pytest.mark.skipif(PWSH is None, reason="PowerShell 7 (pwsh) is required")


def run_usage(tmp_path, call):
    script = r"""
$ast=[System.Management.Automation.Language.Parser]::ParseFile($env:PIECE_SOURCE,[ref]$null,[ref]$null)
$f=$ast.Find({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-PieceUsage'},$true)
if(-not $f){throw 'missing Write-PieceUsage'}; Invoke-Expression $f.Extent.Text
""" + "\n" + call
    env = dict(
        os.environ,
        LOCALAPPDATA=str(tmp_path / "local"),
        PIECE_SOURCE=str(SOURCE),
    )
    result = subprocess.run(
        [PWSH, "-NoProfile", "-NonInteractive", "-Command", script],
        env=env,
        capture_output=True,
        text=True,
        timeout=120,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
    )
    assert result.returncode == 0, result.stderr
    usage_file = tmp_path / "local" / "AIAgents" / "usage.jsonl"
    if not usage_file.exists():
        return []
    return [json.loads(line) for line in usage_file.read_text(encoding="utf-8-sig").splitlines()]


CALL = "Write-PieceUsage -Agent oc -Model m -Effort low -Job j -In 100 -Cached 40 -Out 20 -Reasoning 5 -Steps 3 -Secs 9 -Result pass"


def test_plain_usage_call_writes_expected_record(tmp_path):
    records = run_usage(tmp_path, CALL)

    assert len(records) == 1
    record = records[0]
    assert record["total"] == 125
    assert record["in"] == 100
    assert record["cached"] == 40
    assert record["out"] == 20
    assert record["agent"] == "oc"
    assert record["model"] == "m"
    assert record["source"] == "piece"


def test_codex_totals_do_not_add_reasoning_twice(tmp_path):
    records = run_usage(tmp_path, CALL + " -CodexTotals")

    assert len(records) == 1
    assert records[0]["total"] == 120


def test_unavailable_usage_writes_null_totals_and_tokens(tmp_path):
    records = run_usage(tmp_path, CALL + " -UsageUnavailable")

    assert len(records) == 1
    for field in ("total", "in", "cached", "out"):
        assert records[0][field] is None


def test_two_calls_append_records_and_create_folder(tmp_path):
    records = run_usage(tmp_path, CALL + "; " + CALL.replace("-Job j", "-Job second"))

    assert len(records) == 2
    assert [record["job"] for record in records] == ["j", "second"]
