from pathlib import Path
import re


ROOT = Path(__file__).parents[1]


def test_piece_cap_defaults_match_guide():
    piece = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")
    guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert re.search(r"\[int\]\$MaxSteps\s*=\s*15\b", piece)
    assert re.search(r"\[int\]\$Budget\s*=\s*500000\b", piece)
    assert re.search(r"\[int\]\$TimeoutMin\s*=\s*15\b", piece)
    assert re.search(r"-MaxSteps.*default\s+15", guide, re.IGNORECASE)
    assert re.search(r"-Budget.*default\s+500K", guide, re.IGNORECASE)
    assert re.search(r"-TimeoutMin.*default\s+15", guide, re.IGNORECASE)
