from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
USAGE_TESTS = ROOT / "tests" / "Usage.Tests.ps1"


def _text():
    return USAGE_TESTS.read_text(encoding="utf-8")


def test_private_account_word_removed():
    assert ("bin" + "ho") not in _text().lower()


def test_fixture_uses_env_override():
    assert "AIAGENTS_CLAUDE_ACCOUNT_LABELS" in _text()
