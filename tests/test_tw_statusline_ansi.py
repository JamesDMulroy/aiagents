from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "statusline" / "claude.ps1"


def test_claude_statusline_enables_ansi_and_defines_colour_helper():
    source = SOURCE.read_text(encoding="utf-8")

    assert re.search(
        r"try\s*\{\s*if\s*\(\s*\$PSStyle\s*\)\s*\{\s*"
        r"\$PSStyle\.OutputRendering\s*=\s*['\"]Ansi['\"]",
        source,
    )
    assert re.search(
        r"function\s+C\s*\(\s*\[string\]\$code\s*,\s*"
        r"\[string\]\$text\s*\)\s*\{[^}]*\$E\[\$\{code\}m"
        r"[^}]*\$E\[0m",
        source,
        re.DOTALL,
    )
