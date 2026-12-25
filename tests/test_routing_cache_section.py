from pathlib import Path
import re


GUIDE = Path(__file__).resolve().parents[1] / "docs" / "AI-ROUTING.md"
TITLE = "## Prompt cache: measured share and causes of misses"


def test_routing_cache_section():
    text = GUIDE.read_text(encoding="utf-8")
    assert text.count(TITLE) == 1
    section = text.split(TITLE, 1)[1].split("\n## ", 1)[0]
    assert "bin/cache-share.py" in section

    table = [line for line in section.splitlines() if line.startswith("|")]
    assert table
    for column in ("Worker", "Model", "Pieces", "Cached share", "First call", "Resumed call"):
        assert column in table[0]
    assert len(table) >= 9  # header, separator, six data rows, total
    assert any(line.startswith("| total") for line in table)

    for cause in (
        "No provider cache",
        "First call of a session",
        "Changed model, effort or tools mid-session",
        "Records without token counts",
    ):
        assert f"**{cause}**" in section
    assert re.search(r"(?m)^oc: no pieces in this window", section)
    assert all(len(line) <= 160 for line in section.splitlines())
