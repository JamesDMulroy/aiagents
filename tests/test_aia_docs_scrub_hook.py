from pathlib import Path


DOCS = Path(__file__).parent.parent / "docs"
FILES = ["HOOK-REPAIR.md"]


def test_docs_hold_no_private_words():
    for name in FILES:
        text = (DOCS / name).read_text(encoding="utf-8").lower()

        assert "ja" + "mes" not in text, name
        assert "hooks-engine-" + "ja" + "mes" not in text, name
        assert "hooks-engine-" + "flux" not in text, name
