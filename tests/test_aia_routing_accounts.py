import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ROUTING = ROOT / "docs" / "AI-ROUTING.md"


def _head():
    lines = ROUTING.read_text(encoding="utf-8").splitlines()
    return "\n".join(lines[:60])


def test_no_email_address():
    assert re.search(r"[\w.+-]+@[\w-]+(\.[\w-]+)+", _head()) is None


def test_private_words_absent():
    head = _head().lower()
    for word in ("summit" + "flux", "bin" + "ho", "ja" + "mes@"):
        assert word not in head


def test_generic_account_wording():
    head = _head()
    assert "your Claude Max account" in head
    assert "your ChatGPT Plus account" in head
    assert "Claude, Max 20x" in head


def test_key_file_named_by_setting():
    head = _head()
    assert "opencodeKeyFile" in head
    assert ".ke" + "ys" not in head
