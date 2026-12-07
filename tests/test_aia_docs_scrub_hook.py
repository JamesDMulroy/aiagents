from pathlib import Path


DOCS = Path(__file__).parent.parent / "docs"
FILES = ["HOOK-REPAIR.md", "PID-IDENTITY-20261009.md"]


def test_docs_hold_no_private_words():
    for name in FILES:
        text = (DOCS / name).read_text(encoding="utf-8").lower()

        assert "ja" + "mes" not in text, name
        assert "hooks-engine-" + "ja" + "mes" not in text, name
        assert "hooks-engine-" + "flux" not in text, name


def test_pid_identity_keeps_path_with_user_placeholder():
    text = (DOCS / "PID-IDENTITY-20261009.md").read_text(encoding="utf-8")

    assert "C:\\Users\\<user>\\.codex\\thread-writer-locks\\" in text
