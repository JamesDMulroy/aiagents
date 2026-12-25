from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_work_claims_lock_exclusively_before_moving_piece_to_running():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    work = queue_script[queue_script.index("    'work' {"):queue_script.index("    'status' {")]

    lock_claim = re.search(
        r"if\s*\(\$p\.lock\)\s*\{\s*try\s*\{\s*"
        r"\[IO\.File\]::Open\(\(Join-Path\s+\$Q\s+'locks'\s+"
        r"\"\$\(\$p\.lock\)\.lock\"\),\s*'CreateNew'\)\.Dispose\(\)\s*"
        r"\}\s*catch\s*\{\s*continue\s*\}\s*\}",
        work,
    )
    move_to_running = re.search(
        r"Move-Piece\s+\$p\.id\s+pending\s+running", work
    )

    assert lock_claim, "work loop must exclusively create the lock file and skip on failure"
    assert move_to_running, "work loop must move a claimed piece to running"
    assert lock_claim.start() < move_to_running.start(), (
        "lock file must be created before pending is moved to running"
    )
