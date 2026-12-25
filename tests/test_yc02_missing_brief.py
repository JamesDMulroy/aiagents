from pathlib import Path
import re


def test_piece_refuses_missing_brief_with_both_options_named():
    source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    assert re.search(
        r"if\s*\(-not\s+\$Brief\)\s*\{\s*Refuse\s+'no brief \(-Brief or -BriefFile\)\.'\s*\}",
        source,
    )
