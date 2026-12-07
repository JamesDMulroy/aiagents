from pathlib import Path
import re


def test_piece_budget_hard_cap_is_enforced():
    source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    assert re.search(r"\$Hard\s*=\s*@\{[^}]*\bBudget\s*=\s*1500000\b", source)
    assert re.search(r"\$Budget\s+-gt\s+\$Hard\.Budget\)\s*\{\s*Refuse\b", source)
