from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "bin" / "token-report.ps1"


def _source() -> str:
    return SOURCE.read_text(encoding="utf-8")


def test_usage_piece_keys_only_index_piece_rows_with_jobs():
    source = _source()
    match = re.search(
        r"\$usagePieceKeys\s*=\s*@\{\}\s*;\s*foreach\s*\(\$r\s+in\s+\$rows\)\s*\{"
        r"\s*if\s*\(\$r\.source\s+-eq\s+'piece'\s+-and\s+\$r\.job\)\s*\{"
        r"\s*\$usagePieceKeys\[\[string\]\$r\.job\]\s*=\s*\$true\s*\}\s*\}",
        source,
    )
    assert match, "usagePieceKeys must index only piece rows whose job is present"


def test_piece_rows_append_only_when_job_is_empty_or_unseen():
    source = _source()
    match = re.search(
        r"foreach\s*\(\$r\s+in\s+\$pieceRows\)\s*\{\s*"
        r"if\s*\(\s*-not\s+\$r\.job\s+-or\s+-not\s+"
        r"\$usagePieceKeys\.ContainsKey\(\[string\]\$r\.job\)\s*\)\s*\{\s*"
        r"\$rows\s*\+=\s*\$r\s*\}\s*\}",
        source,
    )
    assert match, "piece rows must be appended only when their job is empty or absent from usagePieceKeys"
