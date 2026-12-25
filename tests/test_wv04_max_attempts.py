from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def _function_body(script: str, name: str, next_function: str) -> str:
    start = script.index(f"function {name} {{")
    end = script.index(f"function {next_function} {{", start)
    return script[start:end]


def test_add_piece_defaults_missing_max_attempts_to_three():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    add_piece = _function_body(script, "Add-Piece", "Test-Eligible")

    assert "if (-not $P.ContainsKey('maxAttempts')) { $P.maxAttempts = 3 }" in add_piece


def test_complete_piece_increments_attempts_and_fails_at_max_attempts():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    complete_piece = _function_body(script, "Complete-Piece", "Set-SlotState")

    assert re.search(r"\$P\.attempts\+\+", complete_piece)
    assert re.search(r"if\s*\(\s*\$P\.attempts\s*-lt\s*\$P\.maxAttempts\s*\)\s*\{\s*'pending'\s*\}\s*else\s*\{\s*'failed'\s*\}", complete_piece)
