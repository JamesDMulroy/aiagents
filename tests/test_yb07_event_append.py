from pathlib import Path
import re


def test_write_queue_event_ordered_timestamp_json_and_retry_append():
    source_path = Path(__file__).resolve().parents[1] / "bin" / "queue.ps1"
    source = source_path.read_text(encoding="utf-8")
    match = re.search(
        r"function\s+Write-QueueEvent\s*\{(?P<body>.*?)\n\}",
        source,
        flags=re.IGNORECASE | re.DOTALL,
    )
    assert match, "Write-QueueEvent function not found"
    body = match.group("body")

    assert re.search(
        r"\[ordered\]\s*@\s*\{\s*ts\s*=\s*\[DateTime\]::UtcNow\.ToString\('o'\)",
        body,
        flags=re.IGNORECASE,
    ), "event timestamp must be first in an ordered object and use UTC round-trip format"
    assert re.search(
        r"ConvertTo-Json\s+-Compress\s+-Depth\s+5",
        body,
        flags=re.IGNORECASE,
    ), "events must use compressed JSON at depth 5"
    assert re.search(
        r"for\s*\(\s*\$i\s*=\s*0\s*;\s*\$i\s*-lt\s*50\s*;\s*\$i\+\+\s*\)",
        body,
        flags=re.IGNORECASE,
    ), "event append must retry in a 50-iteration loop"
    assert re.search(
        r"\[IO\.File\]::AppendAllText\(\s*\$EventFile\s*,\s*\$line\s*\+\s*\"`n\"\s*\)",
        body,
        flags=re.IGNORECASE,
    ), "serialized events must be appended to EventFile with a newline"
