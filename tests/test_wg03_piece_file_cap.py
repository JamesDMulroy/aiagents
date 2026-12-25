from pathlib import Path
import re


def test_piece_gate_caps_requested_files_at_twelve():
    source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    assert re.search(r"\$Hard\s*=\s*@\{[^}]*\bFiles\s*=\s*12\b", source)
    assert re.search(
        r"if\s*\(\s*\$Files\.Count\s*-gt\s*\$Hard\.Files\s*\)\s*\{\s*Refuse",
        source,
    )
