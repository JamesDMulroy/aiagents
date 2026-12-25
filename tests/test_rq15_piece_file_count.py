from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_piece_gate_rejects_more_than_twelve_files():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert "$Hard = @{ Files = 12;" in source
    assert "$Files.Count -gt $Hard.Files" in source
    assert "Refuse \"$($Files.Count) files." in source


def test_routing_guide_permits_one_to_twelve_files():
    guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert "1 to 12 `-Files`" in guide
