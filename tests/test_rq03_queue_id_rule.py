from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_add_piece_uses_required_id_regex():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    add_piece = queue_script[queue_script.index("function Add-Piece"):]

    assert re.search(
        r"\$P\.id\s+-notmatch\s+'\^\[A-Za-z0-9\]\[A-Za-z0-9\._-\]\{0,63\}\$'",
        add_piece,
    )


def test_queue_docs_state_id_characters_and_length():
    docs = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    assert re.search(r"letters, digits, `\.`?, `?_`?, or `?-`?", docs, re.IGNORECASE)
    assert re.search(r"at most 64 characters", docs, re.IGNORECASE)
