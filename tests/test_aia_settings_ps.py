import re
from pathlib import Path

import pytest

SETTINGS_PS1 = Path(__file__).resolve().parent.parent / "src" / "settings.ps1"

PRIVATE_WORDS = ["ja" + "mes"]


@pytest.fixture(scope="module")
def text():
    return SETTINGS_PS1.read_text(encoding="utf-8")


@pytest.mark.parametrize("name", ["Get-AiSettingsPath", "ConvertTo-AiSettingEnvName", "Get-AiSetting"])
def test_function_is_defined(text, name):
    assert re.search(r"^\s*function\s+" + re.escape(name) + r"\b", text, re.MULTILINE | re.IGNORECASE)


@pytest.mark.parametrize("needle", ["AIAGENTS_CONFIG", "LOCALAPPDATA", "ConvertFrom-Json", "ExpandEnvironmentVariables"])
def test_required_string_present(text, needle):
    assert needle in text


def test_no_null_coalescing_operator(text):
    assert "??" not in text


def test_no_ps7_only_syntax(text):
    assert "-AsHashtable" not in text
    assert "?." not in text
    assert not re.search(r"\?\s[^\n]*\s:\s", text)


@pytest.mark.parametrize("word", PRIVATE_WORDS)
def test_no_private_words(text, word):
    assert word not in text.lower()


def test_standalone_has_no_dot_sourcing_or_imports(text):
    assert not re.search(r"^\s*\.\s+\S", text, re.MULTILINE)
    assert "Import-Module" not in text
