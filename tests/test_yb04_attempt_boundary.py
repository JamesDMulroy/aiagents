from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_complete_piece_increments_attempts_before_default_boundary_decision():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    start = script.index("function Complete-Piece {")
    end = script.index("function Set-SlotState {", start)
    complete_piece = script[start:end]

    assert re.search(r"\$P\.attempts\+\+", complete_piece)
    assert re.search(
        r"default\s*\{.*?if\s*\(\s*\$P\.attempts\s*-lt\s*\$P\.maxAttempts\s*\)\s*"
        r"\{\s*'pending'\s*\}\s*else\s*\{\s*'failed'\s*\}",
        complete_piece,
        re.DOTALL,
    )


def test_add_piece_defaults_max_attempts_only_when_key_is_absent():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    start = script.index("function Add-Piece {")
    end = script.index("function Test-Eligible {", start)
    add_piece = script[start:end]

    assert re.search(
        r"if\s*\(\s*-not\s+\$P\.ContainsKey\('maxAttempts'\)\s*\)\s*"
        r"\{\s*\$P\.maxAttempts\s*=\s*3\s*\}",
        add_piece,
    )
