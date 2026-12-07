from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_piece_hard_step_cap_is_30_and_excessive_max_steps_are_refused():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(r"\$Hard\s*=\s*@\{[^}]*\bSteps\s*=\s*30\b", source)
    assert re.search(r"if\s*\(\s*\$MaxSteps\s*-gt\s*\$Hard\.Steps\s*\)\s*\{\s*Refuse\b", source)
