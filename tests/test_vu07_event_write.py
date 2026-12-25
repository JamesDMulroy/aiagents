from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_queue_event_writer_appends_timestamped_compact_json_line():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    writer = queue_script[
        queue_script.index("function Write-QueueEvent {"):
        queue_script.index("\nfunction Get-Piece {")
    ]

    assert re.search(
        r"\[ordered\]@\{\s*ts\s*=\s*\[DateTime\]::UtcNow\.ToString\('o'\)",
        writer,
    ), "event writer must add a UTC round-trip timestamp"
    assert re.search(
        r"\|\s*ConvertTo-Json\s+-Compress\s+-Depth\s+5",
        writer,
    ), "event writer must serialize compact JSON at depth 5"
    assert re.search(
        r"\[IO\.File\]::AppendAllText\(\$EventFile,\s*\$line\s*\+\s*\"`n\"\)",
        writer,
    ), "event writer must append the JSON line with a newline through AppendAllText"
