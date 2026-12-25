from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
LEDGER_PATH = r"%LOCALAPPDATA%\AIAgents\pieces.jsonl"
SCRIPT_LEDGER_CONSTRUCTION = r"Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl'"


def test_piece_ledger_path_is_consistent_between_script_and_guide():
    piece_script = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")
    routing_guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert SCRIPT_LEDGER_CONSTRUCTION in piece_script
    assert LEDGER_PATH in routing_guide
