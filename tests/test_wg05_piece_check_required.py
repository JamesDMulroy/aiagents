from pathlib import Path


def test_piece_gate_requires_check_unless_doc():
    source = (Path(__file__).resolve().parents[1] / "bin" / "piece.ps1").read_text(
        encoding="utf-8"
    )

    assert "if (-not $Check -and -not $Doc)" in source
    assert "Refuse 'no -Check." in source

