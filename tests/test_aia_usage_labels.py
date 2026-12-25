from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
USAGE = ROOT / "src" / "usage.ps1"


def _text():
    return USAGE.read_text(encoding="utf-8")


def test_private_account_word_removed():
    assert ("bin" + "ho") not in _text().lower()


def test_label_map_comes_from_setting():
    assert "claudeAccountLabels" in _text()


def test_script_variable_removed():
    assert "$script:ClaudeAccountLabel" not in _text()


def test_display_label_uses_helper():
    assert "_ai-claude-label-map" in _text()
