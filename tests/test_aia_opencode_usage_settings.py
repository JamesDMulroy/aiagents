from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LAUNCH = ROOT / "bin" / "opencode-launch.ps1"

PRIVATE_WORDS = [
    "ja" + "mes",
    "summit" + "flux",
    "Bin" + "ho Tech",
    "bin" + "ho",
    ".keys" + "\\",
]


def _text():
    return LAUNCH.read_text(encoding="utf-8")


def test_no_private_words_in_file():
    text = _text().lower()
    for word in PRIVATE_WORDS:
        assert word.lower() not in text


def test_user_agent_setting_used():
    assert "opencodeUserAgent" in _text()


def test_neutral_user_agent_default():
    assert "aiagents-oc-usage" in _text()


def test_throw_names_env_and_setting():
    text = _text()
    assert "OPENCODE_API_KEY not set" in text
    assert "opencodeKeyFile" in text
