from pathlib import Path
import re


def test_piece_brief_character_cap_is_enforced():
    source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    assert re.search(r"\$Hard\s*=\s*@\{[^}]*\bBriefChars\s*=\s*12000\b", source)
    assert re.search(
        r"\$Brief\.Length\s*-gt\s*\$Hard\.BriefChars", source
    )
