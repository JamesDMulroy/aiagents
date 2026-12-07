from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_jimmy_rounds_are_clamped_to_three_through_five():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert '"$([Math]::Max(3, [Math]::Min(5, $MaxSteps)))"' in source
