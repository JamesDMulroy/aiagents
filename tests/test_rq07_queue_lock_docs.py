from pathlib import Path
import re


ROOT = Path(__file__).parents[1]


def test_queue_lock_claim_and_documentation_agree():
    queue = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    guide = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    assert re.search(
        r"Test-Eligible.*?Join-Path\s+\$Q\s+'locks'\s+\"\$\(\$P\.lock\)\.lock\"",
        queue,
        re.DOTALL,
    )
    assert re.search(
        r"pieces with the same `?Lock`?.*?not run concurrently",
        guide,
        re.IGNORECASE | re.DOTALL,
    )
