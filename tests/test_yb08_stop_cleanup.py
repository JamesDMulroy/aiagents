from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_work_loop_checks_stop_file_and_cleans_up_in_finally():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    work = queue_script[queue_script.index("    'work' {"):queue_script.index("    'status' {")]

    assert re.search(r"while\s*\(\s*-not\s+\(Test-Path\s+\$stopFile\)\s*\)", work)

    finally_block = work[work.index("        } finally {"):]
    assert re.search(r"Set-SlotState\s+\$Slot\s+'stopped'\s+\$null", finally_block)
    assert re.search(r"Remove-Item\s+\$stopFile\s+-ErrorAction\s+Ignore", finally_block)
    assert re.search(r"Write-QueueEvent\s+@\{\s*event\s*=\s*'slot-stop'", finally_block)
