import importlib.util
from pathlib import Path

import pytest

PATH = Path(__file__).resolve().parents[1] / "bin" / "browser-review.py"
spec = importlib.util.spec_from_file_location("browser_review_gate_mod", PATH)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def piece(classifications, qc_state="accepted", piece_id="p1"):
    return {
        "id": piece_id,
        "artifact_sha256": "a" * 64,
        "classifications": classifications,
        "qc_state": qc_state,
    }


def test_backend_accepted_is_allowed():
    assert mod.browser_gate(piece(["backend"])) == (True, "browser review not-required")


def test_ui_without_receipt_is_held():
    allowed, note = mod.browser_gate(piece(["ui"]))
    assert allowed is False
    assert note.startswith("browser review missing - held: ")
    assert "browser-review-missing" in note


def test_qc_pending_is_held():
    allowed, note = mod.browser_gate(piece(["backend"], qc_state="pending"))
    assert allowed is False
    assert "qc-not-accepted" in note


def test_ui_with_accepting_receipt_is_allowed():
    receipt = {
        "piece_id": "p1",
        "artifact_sha256": "a" * 64,
        "reviewer": "external-browser",
        "verdict": "accept",
        "evidence": ["shot-1"],
    }
    assert mod.browser_gate(piece(["ui"]), receipt) == (True, "browser review accepted")


def test_empty_id_raises():
    with pytest.raises(ValueError):
        mod.browser_gate(piece(["backend"], piece_id=""))
