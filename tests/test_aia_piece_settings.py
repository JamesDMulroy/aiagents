from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PIECE = ROOT / "bin" / "piece.ps1"

PRIVATE_WORDS = [
    "ja" + "mes",
    "bin" + "ho",
]


def _text():
    return PIECE.read_text(encoding="utf-8")


def test_no_private_words():
    text = _text().lower()
    for word in PRIVATE_WORDS:
        assert word not in text


def test_owner_rule_comment_neutral():
    assert "Owner rule (repeated many times)" in _text()


def test_provider_map_comes_from_setting():
    text = _text()
    assert "pieceProviders" in text
    assert "Get-AiSetting" in text


def test_retired_alt_launcher_is_gone():
    text = _text()
    assert "claude-alt-only.ps1" not in text


def test_settings_dot_sourced():
    text = _text()
    assert "src\\settings.ps1" in text
    assert text.index("src\\settings.ps1") > text.index("[int]$TimeoutMin")
