from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_work_claims_lock_before_move_and_removes_it_when_move_fails():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    work = queue_script[queue_script.index("    'work' {"):queue_script.index("    'status' {")]

    lock_claim = re.search(
        r"if\s*\(\$p\.lock\)\s*\{\s*"
        r"try\s*\{\s*\[IO\.File\]::Open\(\(Join-Path\s+\$Q\s+'locks'\s+"
        r"\"\$\(\$p\.lock\)\.lock\"\),\s*'CreateNew'\)\.Dispose\(\)\s*"
        r"\}\s*catch\s*\{\s*continue\s*\}\s*\}",
        work,
    )
    move_to_running = re.search(
        r"if\s*\(Move-Piece\s+\$p\.id\s+pending\s+running\)\s*\{\s*"
        r"\$claimed\s*=\s*Get-Piece\s+running\s+\$p\.id;\s*break\s*\}",
        work,
    )
    remove_failed_claim = re.search(
        r"\}\s*"
        r"if\s*\(\$p\.lock\)\s*\{\s*Remove-Item\s*"
        r"\(Join-Path\s+\$Q\s+'locks'\s+\"\$\(\$p\.lock\)\.lock\"\)",
        work,
        re.DOTALL,
    )

    assert lock_claim, "work loop must create the lock with CreateNew and skip if it already exists"
    assert move_to_running, "work loop must move a piece to running after claiming its lock"
    assert remove_failed_claim, "work loop must remove the claimed lock when Move-Piece fails"
    assert lock_claim.start() < move_to_running.start()
    assert move_to_running.start() < remove_failed_claim.start()
