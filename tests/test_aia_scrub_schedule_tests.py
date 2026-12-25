from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCHEDULE_TESTS = ROOT / "tests" / "Schedule.Tests.ps1"


def _text():
    return SCHEDULE_TESTS.read_text(encoding="utf-8")


def test_private_person_name_removed():
    assert ("ja" + "mes") not in _text().lower()


def test_private_codex_suffix_removed():
    assert ("fl" + "ux") not in _text().lower()


def test_neutral_fixtures_present():
    text = _text()
    assert "Alex" in text
    assert "alice" in text
    assert ".codex-alt" in text
