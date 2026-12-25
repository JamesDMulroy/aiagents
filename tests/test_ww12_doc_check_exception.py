from pathlib import Path
import re


def test_doc_exempts_piece_from_required_check():
    source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    refusal = re.search(
        r"if\s*\(\s*(-not\s+\$Check\s+-and\s+-not\s+\$Doc)\s*\)\s*\{\s*Refuse",
        source,
        flags=re.IGNORECASE,
    )

    assert refusal, "missing-check refusal must require both no -Check and no -Doc"

    missing_check, missing_doc = refusal.group(1).lower().split(" -and ")
    assert missing_check == "-not $check"
    assert missing_doc == "-not $doc"
