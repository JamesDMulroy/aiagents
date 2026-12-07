from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_piece_gate_accepts_all_rq14_worker_types():
    piece_script = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    for worker in ("oc", "cj", "cf", "cc", "jimmy"):
        assert worker in piece_script
    assert "ValidateSet('oc', 'cj', 'cf', 'cc', 'jimmy')" in piece_script


def test_routing_guide_lists_all_available_ais():
    routing_guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    for worker in ("cc", "cf", "cj", "jimmy", "oc"):
        assert worker in routing_guide
