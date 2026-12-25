"""Source-scope evidence for the XW04 plan blocker.

The plan calls for checking bin/queue.ps1 and bin/piece.ps1, but provides no
complete source inventory. This test records the relevant claim in the named
piece source; it cannot establish that the omitted inventory is complete.
"""

from pathlib import Path


def test_piece_source_declares_single_piece_file_ownership():
    source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    # Ownership is now a live per-directory lock (PID + start time), not the
    # old pieces.jsonl ledger claim on individual source files.
    assert "Current process ownership is enforced by the PID + start-time lock" in source
    assert "must not permanently reserve their source files" in source
    assert "another piece is already running in" in source
