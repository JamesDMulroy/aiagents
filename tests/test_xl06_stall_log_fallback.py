from pathlib import Path
import re


SOURCE = (Path(__file__).resolve().parents[1] / "bin" / "queue.ps1").read_text(encoding="utf-8")


def test_get_signal_uses_latest_piece_log_or_slot_since_for_stall_age():
    signal = SOURCE.split("function Get-Signal", 1)[1].split("\nfunction ", 1)[0]

    assert re.search(
        r'Get-ChildItem\s+\(Join-Path\s+\$Q\s+\'logs\'\)\s+-Filter\s+"\$\(\$s\.piece\)\.\*\.log"\s+'
        r'\|\s*Sort-Object\s+LastWriteTimeUtc\s+\|\s*Select-Object\s+-Last\s+1',
        signal,
    )
    assert re.search(
        r'\$moved\s*=\s*if\s*\(\$log\)\s*\{\s*\$log\.LastWriteTimeUtc\s*\}\s*'
        r'else\s*\{\s*\(\[DateTime\]\$s\.since\)\.ToUniversalTime\(\)\s*\}',
        signal,
    )
    assert re.search(
        r'\(\$now\s*-\s*\$moved\)\.TotalMinutes\s*-ge\s*\$StallMinutes',
        signal,
    )
