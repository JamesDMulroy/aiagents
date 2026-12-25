import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
EXAMPLE = ROOT / "config" / "browser-review.example.json"
SCRIPT = ROOT / "bin" / "browser-review.py"

KEYS = {"reviewer", "verdicts", "kinds_needing_review", "kinds_without_review"}


def load():
    return json.loads(EXAMPLE.read_text())


def test_keys_are_exactly_the_four():
    assert set(load().keys()) == KEYS


def test_value_types():
    data = load()
    assert isinstance(data["reviewer"], str)
    for key in KEYS - {"reviewer"}:
        value = data[key]
        assert isinstance(value, list) and value
        assert all(isinstance(item, str) for item in value)


def test_every_string_appears_quoted_in_script():
    data = load()
    text = SCRIPT.read_text()
    strings = [data["reviewer"]]
    for key in KEYS - {"reviewer"}:
        strings.extend(data[key])
    for value in strings:
        assert '"%s"' % value in text


def test_kinds_are_the_four_with_no_repeat():
    data = load()
    kinds = data["kinds_needing_review"] + data["kinds_without_review"]
    assert len(kinds) == len(set(kinds))
    assert set(kinds) == {"page", "ui", "user-facing-text", "backend"}


def test_file_text_has_no_paths_or_accounts():
    text = EXAMPLE.read_text()
    assert "\\" not in text
    assert "/home" not in text
    assert "@" not in text
    assert "C:" not in text
