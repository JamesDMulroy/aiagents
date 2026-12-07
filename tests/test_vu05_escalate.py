from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def _function_body(script: str, name: str, next_function: str) -> str:
    start = script.index(f"function {name} {{")
    end = script.index(f"function {next_function} {{", start)
    return script[start:end]


def test_get_step_uses_indexed_escalation_and_splits_to_model_once():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    get_step = _function_body(script, "Get-Step", "Invoke-Piece")

    assert "$P.step -gt 0 -and $P.escalate" in get_step
    assert re.search(
        r"\$e\s*=\s*@\(\$P\.escalate\)\[\[Math\]::Min\(\$P\.step,\s*@\(\$P\.escalate\)\.Count\)\s*-\s*1\]",
        get_step,
    )
    assert "$to, $model = $e -split ':', 2" in get_step


def test_complete_piece_advances_step_after_two_failures_when_more_steps_exist():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    complete_piece = _function_body(script, "Complete-Piece", "Set-SlotState")

    assert "$moreSteps = $P.escalate -and $P.step -lt @($P.escalate).Count" in complete_piece
    assert re.search(
        r"\$P\.stepFails\s*=\s*\[int\]\$P\.stepFails\s*\+\s*1\s*\n\s*if\s*\(\$P\.stepFails\s*-ge\s*2\s*-and\s*\$moreSteps\)\s*\{\s*\$P\.step\+\+",
        complete_piece,
    )
