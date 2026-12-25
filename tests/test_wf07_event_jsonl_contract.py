from pathlib import Path
import re


def test_write_queue_event_timestamp_and_jsonl_contract():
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
        r"\[DateTime\]::UtcNow\.ToString\('o'\)", body, flags=re.IGNORECASE
    ), "event timestamp must use the UTC round-trip format"
    assert re.search(r"ConvertTo-Json\s+-Compress", body, flags=re.IGNORECASE), (
        "events must be serialized as compressed JSON"
    )
    assert re.search(
        r"\[IO\.File\]::AppendAllText\(\s*\$EventFile\s*,\s*\$line\s*\+\s*\"`n\"\s*\)",
        body,
        flags=re.IGNORECASE,
    ), "serialized events must be appended to EventFile with a newline"
