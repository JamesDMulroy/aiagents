from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_piece_field_docs_define_lock_serialization():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    piece_fields = script[script.index("# Piece fields:") : script.index("[CmdletBinding")]

    assert re.search(r"Lock\s*\(pieces with the same lock never run at the same time", piece_fields)


def test_eligibility_checks_queue_lock_before_succeeding():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    eligible = script[script.index("function Test-Eligible") : script.index("function Get-Step")]

    lock_check = re.search(
        r"if\s*\(\$P\.lock\s+-and\s+\(Test-Path\s+\(Join-Path\s+\$Q\s+'locks'\s+\"\$\(\$P\.lock\)\.lock\"\)\)\)\s*\{\s*return\s+\"lock\s+\$\(\$P\.lock\)\"\s*\}",
        eligible,
    )
    eligible_success = re.search(r"return\s+\$null", eligible)

    assert lock_check
    assert eligible_success
    assert lock_check.start() < eligible_success.start()
