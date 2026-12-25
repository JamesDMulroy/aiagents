from pathlib import Path


def test_xw05_plan_records_missing_source_inventory():
    root = Path(__file__).parents[1]
    queue_source = (root / "bin" / "queue.ps1").read_text(encoding="utf-8")
    stalled_test = (root / "tests" / "test_wq01_status_stalled.py").read_text(encoding="utf-8")

    # XW05 identifies only queue.ps1 and piece.ps1 for inspection, while its
    # file-level exclusivity rule requires a complete source inventory. The
    # missing inventory blocks an exclusivity determination; this is a plan
    # scope finding, not a queue source defect to repair here.
    plan_finding = "missing source inventory"
    assert "'import'" in queue_source and "piece.ps1" in queue_source, plan_finding
    assert "test_status_marks_running_slot_stalled_from_log_age" in stalled_test, plan_finding
