from pathlib import Path
import re


ROOT = Path(__file__).parents[1]


def test_piece_brief_refusal_uses_length_against_hard_limit():
    piece_source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(r"\$Hard\s*=\s*@\{[^}]*\bBriefChars\s*=\s*12000\b", piece_source)
    assert re.search(r"if\s*\(\s*\$Brief\.Length\s*-gt\s*\$Hard\.BriefChars\s*\)\s*\{\s*Refuse", piece_source)
