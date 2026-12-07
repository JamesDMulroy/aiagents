from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def _function_body(script: str, name: str, next_function: str) -> str:
    start = script.index(f"function {name} {{")
    end = script.index(f"function {next_function} {{", start)
    return script[start:end]


def test_get_step_indexes_escalation_from_piece_step():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    get_step = _function_body(script, "Get-Step", "Invoke-Piece")

    assert re.search(
        r"\$e\s*=\s*@\(\$P\.escalate\)\[\[Math\]::Min\(\$P\.step,\s*@\(\$P\.escalate\)\.Count\)\s*-\s*1\]",
        get_step,
    )


def test_code_2_increments_step_when_an_escalation_step_remains():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    complete_piece = _function_body(script, "Complete-Piece", "Set-SlotState")

    assert re.search(
        r"2\s*\{\s*if\s*\(\$moreSteps\)\s*\{\s*\$P\.step\+\+",
        complete_piece,
    )


def test_ordinary_failure_increments_step_after_two_step_failures():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    complete_piece = _function_body(script, "Complete-Piece", "Set-SlotState")

    assert re.search(
        r"default\s*\{.*?\$P\.stepFails\s*=\s*\[int\]\$P\.stepFails\s*\+\s*1\s*"
        r"if\s*\(\$P\.stepFails\s*-ge\s*2\s*-and\s*\$moreSteps\)\s*\{\s*\$P\.step\+\+",
        complete_piece,
        re.DOTALL,
    )
