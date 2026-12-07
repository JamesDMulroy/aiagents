from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_work_checks_eligibility_then_claims_lock_then_moves_piece():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    work = queue_script[queue_script.index("    'work' {"):queue_script.index("    'status' {")]

    eligible = re.search(r"if\s*\(Test-Eligible\s+\$p\s+\$Tags\)\s*\{\s*continue\s*\}", work)
    lock_claim = re.search(
        r"if\s*\(\$p\.lock\)\s*\{\s*try\s*\{\s*"
        r"\[IO\.File\]::Open\(\(Join-Path\s+\$Q\s+'locks'\s+"
        r"\"\$\(\$p\.lock\)\.lock\"\),\s*'CreateNew'\)\.Dispose\(\)\s*"
        r"\}\s*catch\s*\{\s*continue\s*\}\s*\}",
        work,
    )
    move_to_running = re.search(r"Move-Piece\s+\$p\.id\s+pending\s+running", work)

    assert eligible, "work loop must check eligibility and skip ineligible pieces"
    assert lock_claim, "work loop must exclusively create the lock file and continue on a held lock"
    assert move_to_running, "work loop must move a claimed piece from pending to running"
    assert eligible.start() < lock_claim.start() < move_to_running.start(), (
        "work loop must check eligibility, claim the lock, then move pending to running"
    )
