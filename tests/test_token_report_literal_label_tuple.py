"""Use synthetic report labels without account or provider interaction."""
import json
from pathlib import Path
import shutil
import subprocess

import pytest


@pytest.mark.skipif(not shutil.which("pwsh"), reason="PowerShell is unavailable")
def test_token_summary_preserves_distinct_label_tuples(tmp_path):
    script = Path(__file__).resolve().parents[1] / "bin" / "token-report.ps1"
    ledger = tmp_path / "fixture.jsonl"
    sample = [("a | b", "c", 32), ("a", "b | c", 56), ("-", "z", 18), (None, "z", 24)]
    ledger.write_text("".join(json.dumps({
        "agent": agent, "model": model, "total": total, "at": "2026-01-01T01:00:00Z",
    }) + "\n" for agent, model, total in sample))
    result = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(script), "-Since", "2026-01-01T00:00:00Z",
         "-By", "agent,model", "-Json", "-Ledger", str(ledger), "-PieceLedger", str(tmp_path / "empty")],
        text=True, capture_output=True, timeout=15, check=True,
    )
    rows = json.loads(result.stdout)
    assert {(r["agent"], r["model"], r["total"]) for r in rows} == {
        ("a | b", "c", 32), ("a", "b | c", 56), ("-", "z", 18), ("-", "z", 24), ("ALL", "ALL", 130),
    }
