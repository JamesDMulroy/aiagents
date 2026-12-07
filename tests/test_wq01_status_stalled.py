from pathlib import Path
import re


def test_status_marks_running_slot_stalled_from_log_age():
    source = (Path(__file__).parents[1] / "bin" / "queue.ps1").read_text(encoding="utf-8")
    status = re.search(r"'status'\s*\{(?P<body>.*?)\n\s*'events'\s*\{", source, re.S)
    assert status, "status branch should be present"
    body = status.group("body")
    assert "StallMinutes" in body
    assert "LastWriteTimeUtc" in body
    assert re.search(r"(?i)stalled", body)
