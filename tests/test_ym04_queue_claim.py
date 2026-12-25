from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_move_piece_uses_file_move_and_returns_false_when_move_throws():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    move_piece = queue_script[
        queue_script.index("function Move-Piece {"):
        queue_script.index("\nfunction Add-Piece {", queue_script.index("function Move-Piece {"))
    ]

    atomic_move = re.search(
        r"\[IO\.File\]::Move\(\(Join-Path\s+\$Q\s+\$FromState\s+"
        r'"\$PieceId\.json"\),\s*\(Join-Path\s+\$Q\s+\$ToState\s+'
        r'"\$PieceId\.json"\)\)',
        move_piece,
    )
    false_on_failure = re.search(r"catch\s*\{\s*return\s+\$false\s*\}", move_piece)

    assert atomic_move, "Move-Piece must atomically move the piece from its source state path to its destination state path"
    assert false_on_failure, "Move-Piece must return false when the file move throws"
