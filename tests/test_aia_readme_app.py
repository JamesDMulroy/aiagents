from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
README = ROOT / "README.md"


def _text():
    return README.read_text(encoding="utf-8")


def test_company_word_absent():
    assert ("summit" + "flux") not in _text().lower()


def test_private_path_absent():
    assert ("C:\\Wo" + "rk\\Summit") not in _text()


def test_app_folder_placeholder_present():
    assert "<app folder>" in _text()
