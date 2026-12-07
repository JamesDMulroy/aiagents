from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_write_queue_event_appends_compressed_json_line_and_retries_io_errors():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    match = re.search(
        r"function\s+Write-QueueEvent\s*\{(?P<body>.*?)\n\}",
        script,
        flags=re.IGNORECASE | re.DOTALL,
    )
    assert match, "Write-QueueEvent function not found"
    body = match.group("body")

    assert re.search(r"ConvertTo-Json\s+-Compress", body, flags=re.IGNORECASE), (
        "events must be serialized as compressed JSON"
    )
    assert re.search(
        r"\[IO\.File\]::AppendAllText\(\s*\$EventFile\s*,\s*\$line\s*\+\s*\"`n\"\s*\)",
        body,
        flags=re.IGNORECASE,
    ), "serialized events must be appended to EventFile with a newline"
    assert re.search(
        r"for\s*\(\s*\$i\s*=\s*0\s*;\s*\$i\s*-lt\s*50\s*;\s*\$i\+\+\s*\)",
        body,
        flags=re.IGNORECASE,
    ), "IOException retries must use the bounded 50-attempt loop"
    assert re.search(
        r"catch\s*\[IO\.IOException\]\s*\{\s*Start-Sleep\s+-Milliseconds\s+40\s*\}",
        body,
        flags=re.IGNORECASE,
    ), "IOException must be retried after a short delay"
    assert re.search(r"throw\s+\"could not write \$EventFile\"", body), (
        "exhausting retries must throw"
    )
