from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_jimmy_piece_requires_exactly_one_file():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert "if ($Files.Count -ne 1)" in source
    assert "jimmy writes exactly one file per piece (-Files <one file>)." in source
