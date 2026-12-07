from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_piece_timeout_cap_is_30_minutes_and_refuses_over_cap():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(r"\$Hard\s*=\s*@\{[^}]*\bMinutes\s*=\s*30\b", source)
    assert re.search(
        r"\$TimeoutMin\s*-gt\s*\$Hard\.Minutes\)\s*\{\s*Refuse\b",
        source,
    )
