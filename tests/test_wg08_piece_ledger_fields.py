from pathlib import Path


ROOT = Path(__file__).parents[1]


def test_piece_ledger_path_and_record_fields():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert r"Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'" in source
    assert "to = $To" in source
    assert "files = $Files" in source
    assert "result = $result" in source
    assert "briefChars = $Brief.Length" in source
