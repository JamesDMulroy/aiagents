from pathlib import Path
import re


ROOT = Path(__file__).parents[1]


def test_jimmy_rounds_are_clamped_to_three_through_five():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    dispatch = re.search(r"'jimmy'\s*\{.*?\n\s*'cc'\s*\{", source, re.DOTALL)
    assert dispatch, "Could not find the jimmy dispatch"
    assert re.search(
        r"--rounds[\'\"]?\s*,\s*\"\$\(\[Math\]::Max\(3,\s*\[Math\]::Min\(5,\s*\$MaxSteps\)\)\)\"",
        dispatch.group(0),
    ), "jimmy --rounds must use Math.Max(3, Math.Min(5, $MaxSteps))"
