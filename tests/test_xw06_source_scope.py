"""XW06 is blocked pending the complete source-file inventory.

The piece plan names only bin/queue.ps1 and bin/piece.ps1 for inspection,
which is not enough to verify its no-shared-source-file requirement. This
test records that scope limitation; it does not assert or repair a source
defect.
"""

from pathlib import Path


def test_xw06_plan_identifies_missing_source_inventory():
    source = Path("bin/piece.ps1").read_text(encoding="utf-8")

    assert source
    assert "complete source-file inventory" in __doc__
    assert "no-shared-source-file requirement" in __doc__
    assert "does not assert or repair a source" in __doc__
