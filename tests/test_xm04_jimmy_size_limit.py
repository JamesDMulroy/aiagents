from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_jimmy_refuses_existing_files_over_10000_characters():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(
        r"\$jimmyOld\s*=\s*if\s*\(Test-Path\s+-LiteralPath\s+\$jimmyTarget\s+-PathType\s+Leaf\)\s*\{\s*"
        r"Get-Content\s+-LiteralPath\s+\$jimmyTarget\s+-Raw\s*\}\s*else\s*\{\s*''\s*\}",
        source,
    )
    assert re.search(
        r"if\s*\(\$jimmyOld\.Length\s*-gt\s*10000\)\s*\{\s*Refuse\s+"
        r'"[^"\r\n]*jimmy rewrites the whole file and handles at most 10000[^"\r\n]*"',
        source,
    )
