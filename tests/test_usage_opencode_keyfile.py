from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "src" / "usage-opencode.ps1"


def test_opencode_key_file_setting():
    text = SOURCE.read_text(encoding="utf-8-sig")
    assert "AIAGENTS_OPENCODE_KEY_FILE" in text
    dot_keys_path = r"\.ke" + r"ys[\\/]"
    assert not re.search(dot_keys_path, text)
    key_file_line = next(
        index
        for index, line in enumerate(text.splitlines())
        if "$keyFile = $env:AIAGENTS_OPENCODE_KEY_FILE" in line
    )
    test_path_line = next(
        index
        for index, line in enumerate(text.splitlines())
        if "Test-Path -LiteralPath $keyFile" in line
    )
    assert key_file_line < test_path_line
