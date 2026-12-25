from pathlib import Path
import re


ROOT = Path(__file__).parents[1]


def test_piece_gate_and_routing_guide_use_12000_character_brief_limit():
    piece_source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")
    routing_guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert re.search(r"\$Brief\.Length\s*-gt\s*\$Hard\.BriefChars", piece_source)
    assert re.search(r"brief(?: of|:)? at most 12000 characters", routing_guide, re.IGNORECASE)
