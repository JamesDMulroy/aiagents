"""XW08 names bin/queue.ps1 and bin/piece.ps1 but lacks a complete source inventory."""

from pathlib import Path


def test_xw08_plan_identifies_missing_source_inventory():
    plan = Path(__file__).read_text(encoding="utf-8")

    assert "complete source-file inventory" in plan
    assert "bin/queue.ps1" in plan
    assert "bin/piece.ps1" in plan
