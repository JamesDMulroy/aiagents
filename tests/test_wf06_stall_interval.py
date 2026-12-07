from pathlib import Path
import re


SOURCE = (Path(__file__).resolve().parents[1] / "bin" / "queue.ps1").read_text(encoding="utf-8")


def test_stall_interval_default_and_signal_contract():
    assert re.search(r"\[int\]\$StallMinutes\s*=\s*30\b", SOURCE)
    assert re.search(
        r"\(\$now\s*-\s*\$moved\)\.TotalMinutes\s*-ge\s*\$StallMinutes",
        SOURCE,
    )
    header = SOURCE.split("[CmdletBinding", 1)[0]
    assert re.search(r'"stalled"\s*\(a slot\x27s log has not moved\)', header)
