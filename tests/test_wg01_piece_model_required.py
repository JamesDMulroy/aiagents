from pathlib import Path


def test_piece_requires_explicit_model():
    source = Path("bin/piece.ps1").read_text(encoding="utf-8")

    refusal = next(
        line
        for line in source.splitlines()
        if "ContainsKey('Model')" in line and "Refuse" in line
    )

    assert "-not $Model" in refusal
    assert "-Model <m>" in refusal
