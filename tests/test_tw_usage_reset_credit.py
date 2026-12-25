from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "src" / "usage.ps1"


def _converter_source() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(
        r"function ConvertFrom-CodexRateLimits\b(?P<body>.*?)(?=^function |\Z)",
        source,
        flags=re.MULTILINE | re.DOTALL,
    )
    assert match, "ConvertFrom-CodexRateLimits was not found"
    return match.group("body")


def test_tw03_codex_reset_credit_note_uses_available_count_and_pluralizes():
    body = _converter_source()

    assert re.search(r"\$credits\s*=\s*\$result\.rateLimitResetCredits\.availableCount", body)
    assert re.search(
        r"\$rows\[0\]\.Note\s*=\s*\"\$credits reset credit\$\(if\s*"
        r"\(\$credits\s*-ne\s*1\)\s*\{\s*'s'\s*\}\s*\)\"",
        body,
    )
