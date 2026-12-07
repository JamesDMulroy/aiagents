from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_write_queue_event_serializes_and_appends_one_jsonl_line():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    writer = queue_script[
        queue_script.index("function Write-QueueEvent {"):
        queue_script.index("\nfunction Get-Piece", queue_script.index("function Write-QueueEvent {"))
    ]

    timestamp = re.search(
        r"ts\s*=\s*\[DateTime\]::UtcNow\.ToString\('o'\)", writer
    )
    serialization = re.search(
        r"\|\s*ConvertTo-Json\s+-Compress\s+-Depth\s+5", writer
    )
    append = re.search(
        r'\[IO\.File\]::AppendAllText\(\$EventFile,\s*\$line\s*\+\s*"`n"\)',
        writer,
    )

    assert timestamp, "Write-QueueEvent must create ts from UtcNow in round-trip format"
    assert serialization, "Write-QueueEvent must serialize compressed JSON at depth 5"
    assert append, "Write-QueueEvent must append the serialized line and newline to $EventFile"
