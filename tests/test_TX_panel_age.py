from pathlib import Path


def _panel_age_function() -> str:
    source = (Path(__file__).parents[1] / "src" / "tab.ps1").read_text()
    start = source.index("function _ai-panel-age")
    end = source.index("\n}", start) + 2
    return source[start:end]


def test_panel_age_checks_units_in_descending_order_and_formats_them():
    function = _panel_age_function()

    checks = ["TotalDays", "TotalHours", "TotalMinutes"]
    positions = [function.index(name) for name in checks]
    assert positions == sorted(positions)

    for unit in ("d", "h", "m", "s"):
        assert "'{0}" + unit + "'" in function
