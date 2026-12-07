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


def _head():
    return "\n".join(_text().splitlines()[:60])


def test_no_private_words_in_header():
    head = _head().lower()
    for word in PRIVATE_WORDS:
        assert word.lower() not in head


def test_first_line_neutral():
    assert _text().splitlines()[0] == "# OpenCode Go launcher"


def test_settings_dot_sourced():
    head = _head()
    assert "src\\settings.ps1" in head
    assert "Split-Path -Parent $PSScriptRoot" in head


def test_settings_used():
    head = _head()
    assert "opencodeExtraDirs" in head
    assert "opencodeKeyFile" in head
    assert "Get-AiSetting" in head


def test_default_folder_kept():
    assert "Join-Path $env:USERPROFILE 'tools\\opencode'" in _head()


def test_env_key_precedence_kept():
    assert "if (-not $env:OPENCODE_API_KEY)" in _head()
