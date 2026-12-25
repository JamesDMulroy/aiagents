import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DOC = ROOT / "docs" / "SETTINGS.md"
EXAMPLE = ROOT / "config" / "config.example.json"

EMAIL = re.compile(r"[^\s@]+@[^\s@]+\.[^\s@]+")


def _keys():
    data = json.loads(EXAMPLE.read_text(encoding="utf-8"))
    return [key for key in data if key != "_help"]


def _text():
    return DOC.read_text(encoding="utf-8")


def test_every_example_key_is_in_the_doc():
    text = _text()
    for key in _keys():
        assert key in text, key


def test_doc_has_no_email_address():
    assert not EMAIL.search(_text())


def test_doc_stays_under_120_lines():
    assert len(_text().splitlines()) < 120


def test_doc_names_the_mechanism():
    text = _text()
    for word in (
        "AIAGENTS_CONFIG",
        "AIAGENTS_CLAUDE_ALT_CONFIG_DIR",
        "Get-AiSetting",
        "get_setting",
        "src/settings.ps1",
        "bin/aia_settings.py",
        "accounts.json",
        "src/accounts.ps1",
        "routing.json",
        "config/routing.default.json",
    ):
        assert word in text, word


def test_doc_table_has_one_row_per_key():
    rows = [line for line in _text().splitlines() if line.startswith("| `")]
    names = [line.split("`")[1] for line in rows]
    assert sorted(names) == sorted(_keys())


def test_doc_names_the_reader_of_codex_exe():
    rows = [line for line in _text().splitlines() if line.startswith("| `codexExe`")]
    assert len(rows) == 1
    assert "hooks-engine.integration.py" in rows[0]
    assert "not read" not in _text().lower()
