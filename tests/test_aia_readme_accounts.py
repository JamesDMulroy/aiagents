from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
README = ROOT / "README.md"


def _head():
    lines = README.read_text(encoding="utf-8").splitlines()
    return "\n".join(lines[:70])


def test_company_word_absent():
    assert ("summit" + "flux") not in _head().lower()


def test_account_word_absent():
    assert ("bin" + "ho") not in _head().lower()


def test_alt_launcher_named():
    head = _head()
    assert "`cc` launches Claude on the primary account" in head
    assert "claude-alt-only.ps1" not in head
