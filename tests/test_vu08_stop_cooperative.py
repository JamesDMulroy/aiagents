from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_stop_requests_cooperative_slot_shutdown():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    stop = queue_script[queue_script.index("    'stop' {"):]

    assert re.search(r"if\s*\(\s*-not\s+\$Slot\s*\)\s*\{\s*throw\s+'-Slot is required'\s*\}", stop)
    assert re.search(
        r"Set-Content\s+\(Join-Path\s+\$Q\s+'slots'\s+\"\$Slot\.stop\"\)\s+'stop'",
        stop,
    )


def test_work_loop_honors_and_cleans_up_cooperative_stop_file():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    work = queue_script[queue_script.index("    'work' {"):queue_script.index("    'status' {")]

    assert re.search(r"\$stopFile\s*=\s*Join-Path\s+\$Q\s+'slots'\s+\"\$Slot\.stop\"", work)
    assert re.search(r"while\s*\(\s*-not\s*\(Test-Path\s+\$stopFile\)\s*\)", work)

    cleanup = work[work.index("        } finally {"):]
    assert re.search(r"Set-SlotState\s+\$Slot\s+'stopped'\s+\$null", cleanup)
    assert re.search(r"Remove-Item\s+\$stopFile\s+-ErrorAction\s+Ignore", cleanup)
