from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_stop_requires_slot_and_writes_cooperative_stop_marker():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    stop = queue_script[queue_script.index("    'stop' {"):]

    assert re.search(r"if\s*\(\s*-not\s+\$Slot\s*\)\s*\{\s*throw\s+'-Slot is required'\s*\}", stop)
    assert re.search(
        r"Set-Content\s+\(Join-Path\s+\$Q\s+'slots'\s+\"\$Slot\.stop\"\)\s+'stop'",
        stop,
    )
    assert re.search(r'"slot\s+\$Slot\s+ends after its current piece"', stop)
