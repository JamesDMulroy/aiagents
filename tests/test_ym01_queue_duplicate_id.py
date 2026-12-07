from pathlib import Path
import re


SOURCE = Path(__file__).resolve().parents[1] / "bin" / "queue.ps1"


def test_add_piece_rejects_duplicate_ids_by_state():
    source = SOURCE.read_text(encoding="utf-8")
    add_piece = re.search(r"(?ms)^function\s+Add-Piece\s*\{(.*?)^\}", source)
    assert add_piece, "Add-Piece function not found"
    body = add_piece.group(1)

    valid_id = re.search(r"\$P\.id\s+-notmatch\s+'([^']+)'", body)
    assert valid_id, "Add-Piece id validation not found"
    assert valid_id.group(1) == r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"

    duplicate = re.search(r"if\s*\(Find-State\s+\$P\.id\)\s*\{([^}]*)\}", body)
    assert duplicate, "Add-Piece must check Find-State before accepting an id"
    assert "already exists in the queue" in duplicate.group(1)
    assert re.search(r"\$\(Find-State\s+\$P\.id\)", duplicate.group(1)), (
        "duplicate-id error must name the existing state"
    )
