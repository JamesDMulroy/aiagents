from pathlib import Path


def test_xw03_documents_missing_source_inventory():
    """XW03 is blocked: the plan omits the source inventory needed to avoid file overlap."""
    queue_source = (Path(__file__).parents[1] / "bin" / "queue.ps1").read_text(
        encoding="utf-8"
    )

    # The importer is present and only maps fields before handing them to Add-Piece;
    # no repairable importer defect is identified by this scoped plan.
    assert "'import' {" in queue_source
    assert "Add-Piece $p; $n++" in queue_source
