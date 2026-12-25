from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def _function_body(script: str, name: str, next_function: str) -> str:
    start = script.index(f"function {name} {{")
    end = script.index(f"function {next_function} {{", start)
    return script[start:end]


def test_more_steps_requires_step_below_escalation_count():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    complete_piece = _function_body(script, "Complete-Piece", "Set-SlotState")

    assert "$moreSteps = $P.escalate -and $P.step -lt @($P.escalate).Count" in complete_piece


def test_get_step_supports_to_model_and_model_only_entries():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    get_step = _function_body(script, "Get-Step", "Invoke-Piece")

    assert "$e -match ':'" in get_step
    assert "$to, $model = $e -split ':', 2" in get_step
    assert "else { $model = $e }" in get_step
