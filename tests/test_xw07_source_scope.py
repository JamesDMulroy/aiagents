from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_xw07_documents_missing_source_inventory():
    """The XW07 plan names queue and gate files but supplies no complete source inventory."""
    queue_source = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    gate_source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")
    queue_tests = (ROOT / "tests" / "Queue.Tests.ps1").read_text(encoding="utf-8")

    assert "Join-Path $PSScriptRoot 'piece.ps1'" in queue_source
    assert "-Files" in gate_source
    assert "bin\\queue.ps1" in queue_tests
