from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "statusline" / "claude.ps1"


def _helper_source() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(
        r"function _sl_write_if_changed\b.*?(?=\nfunction )",
        source,
        flags=re.DOTALL,
    )
    assert match, "_sl_write_if_changed helper was not found"
    return match.group(0)


def test_tw11_write_if_changed_rewrites_only_changed_or_stale_content():
    helper = _helper_source()

    assert re.search(
        r"\$old\s*=.*?ReadAllText\(\$path\).*?\n\s*if\s*\(\(\$old\s*-replace\s+\$volatile\s*,\s*''\)\s*-eq\s*\(\$text\.TrimEnd\(\)\s*-replace\s+\$volatile\s*,\s*''\)\)\s*\{\s*return\s+\$false",
        helper,
        flags=re.DOTALL,
    )
    assert "(_sl_age $path) -lt $maxAgeSec" in helper
    assert '[IO.File]::WriteAllText($path, $text + "`r`n")' in helper
    assert re.search(r"WriteAllText\(.*?\)\s*.*?\n\s*return\s+\$true", helper, flags=re.DOTALL)
