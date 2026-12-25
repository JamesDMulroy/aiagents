from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_piece_gate_refusal_reports_three_file_maximum():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert 'Refuse "$($Files.Count) files. A piece touches at most $($Hard.Files).' in source
