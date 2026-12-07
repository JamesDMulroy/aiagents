from pathlib import Path
import re


def test_ai_window_label_source_covers_requested_windows():
    source = (Path(__file__).parents[1] / "src" / "usage.ps1").read_text(
        encoding="utf-8"
    )
    match = re.search(
        r"function\s+_ai-window-label\s*\{(?P<body>.*?)\n\}",
        source,
        flags=re.DOTALL,
    )
    assert match, "_ai-window-label function not found"
    body = match.group("body")

    assert "if ($Minutes -le 0) { return '' }" in body
    assert "if ($Minutes % 10080 -eq 0)" in body
    assert "'weekly'" in body
    assert "if ($Minutes % 1440 -eq 0)" in body
    assert "'daily'" in body
    assert 'return "$($Minutes / 60)h"' in body
    assert 'return "${Minutes}m"' in body
