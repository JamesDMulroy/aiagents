from pathlib import Path


SOURCE = (Path(__file__).parents[1] / "src" / "schedule.ps1").read_text(
    encoding="utf-8-sig"
)


def test_cron_day_matching_contract():
    assert "if ($f.Count -ne 5)" in SOURCE
    assert "StartsWith('*')" in SOURCE
    assert "$domRestricted = -not $f[2].StartsWith('*')" in SOURCE
    assert "$dowRestricted = -not $f[4].StartsWith('*')" in SOURCE
    assert "if ($domRestricted -and $dowRestricted) { return ($domOk -or $dowOk) }" in SOURCE
