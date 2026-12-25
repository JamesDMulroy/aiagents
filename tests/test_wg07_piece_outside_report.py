from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_piece_outside_edits_excludes_allowed_files_and_warns():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    outside = re.search(r"\$outside\s*=.*", source)
    assert outside, "$outside calculation must be present"
    calculation = outside.group(0) + source[outside.end():].split("$finalResult", 1)[0]
    assert re.search(r"\$before\s*-notcontains\s*\$_", calculation)
    assert re.search(r"\$allowed\s*\|\s*Where-Object", calculation)
    assert re.search(r"\$p\s*-eq\s*\$_\s*-or\s*\$p\.EndsWith", calculation)
    assert 'WARNING: edits outside -Files' in source
