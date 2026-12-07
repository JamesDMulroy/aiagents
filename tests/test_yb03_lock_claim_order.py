from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_work_claims_lock_before_move_and_removes_it_when_move_fails():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    work = queue_script[queue_script.index("    'work' {"):queue_script.index("    'status' {")]

    lock_claim = re.search(
        r"if\s*\(\$p\.lock\)\s*\{\s*try\s*\{\s*"
        r"\[IO\.File\]::Open\(\(Join-Path\s+\$Q\s+'locks'\s+"
        r"\"\$\(\$p\.lock\)\.lock\"\),\s*'CreateNew'\)\.Dispose\(\)\s*"
        r"\}\s*catch\s*\{\s*continue\s*\}\s*\}",
        work,
    )
    move_failed_cleanup = re.search(
        r"if\s*\(Move-Piece\s+\$p\.id\s+pending\s+running\)\s*\{\s*"
        r"\$claimed\s*=\s*Get-Piece\s+running\s+\$p\.id\s*;\s*break\s*\}\s*"
        r"if\s*\(\$p\.lock\)\s*\{\s*Remove-Item\s*"
        r"\(Join-Path\s+\$Q\s+'locks'\s+\"\$\(\$p\.lock\)\.lock\"\)\s*"
        r"-ErrorAction\s+Ignore\s*\}",
        work,
    )

    assert lock_claim, "work loop must exclusively create $P.lock with CreateNew"
    assert move_failed_cleanup, "work loop must remove the lock when Move-Piece fails"
    move_to_running = re.search(r"Move-Piece\s+\$p\.id\s+pending\s+running", work)
    assert move_to_running and lock_claim.start() < move_to_running.start(), (
        "work loop must claim $P.lock before moving pending to running"
    )
