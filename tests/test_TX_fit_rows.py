from pathlib import Path


def test_fit_rows_preserves_width_and_segment_keys():
    source = (Path(__file__).parents[1] / "src" / "tab.ps1").read_text(
        encoding="utf-8"
    )

    function = source.split("function _ai-fit-rows", 1)[1].split(
        "# Every live descendant", 1
    )[0]

    assert "$left = [Math]::Max(1, $Width)" in function
    assert "foreach ($k in $s.Keys)" in function
    assert "$t = $t.Substring(0, $left)" in function
