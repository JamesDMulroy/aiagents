from pathlib import Path


def test_ai_sq_uses_single_quoted_value_and_doubles_apostrophes():
    source = (Path(__file__).parents[1] / "src" / "schedule.ps1").read_text(
        encoding="utf-8"
    )

    assert "function _ai-sq" in source
    assert 'return "\'" + ($Text -replace "\'", "\'\'") + "\'"' in source
