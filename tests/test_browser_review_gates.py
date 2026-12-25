import importlib.util
from pathlib import Path

import pytest

PATH = Path(__file__).resolve().parents[1] / "bin" / "browser-review.py"
spec = importlib.util.spec_from_file_location("browser_review_gates_mod", PATH)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def piece(piece_id, classifications=("backend",)):
    return {
        "id": piece_id,
        "artifact_sha256": "a" * 64,
        "classifications": list(classifications),
        "qc_state": "accepted",
    }


def test_two_backend_pieces_are_allowed():
    result = mod.browser_gates([piece("p1"), piece("p2")])
    assert list(result) == ["p1", "p2"]
    assert result["p1"][0] is True
    assert result["p2"][0] is True


def test_ui_piece_without_receipt_is_held():
    result = mod.browser_gates([piece("p1"), piece("p2", ["ui"])])
    assert result["p1"][0] is True
    assert result["p2"][0] is False
    assert "browser-review-missing" in result["p2"][1]


def test_receipts_with_none_value_is_accepted():
    result = mod.browser_gates([piece("p1")], {"p1": None})
    assert result["p1"] == mod.browser_gate(piece("p1"))


def test_receipt_is_looked_up_by_piece_id():
    receipt = {
        "piece_id": "p2",
        "artifact_sha256": "a" * 64,
        "reviewer": "external-browser",
        "verdict": "accept",
        "evidence": ["shot-1"],
    }
    result = mod.browser_gates([piece("p1"), piece("p2", ["ui"])], {"p2": receipt})
    assert result["p2"] == (True, "browser review accepted")


def test_empty_list_raises():
    with pytest.raises(ValueError):
        mod.browser_gates([])


def test_non_list_pieces_raises():
    with pytest.raises(ValueError):
        mod.browser_gates(None)


def test_non_dict_item_raises():
    with pytest.raises(ValueError):
        mod.browser_gates(["p1"])


def test_receipts_list_raises():
    with pytest.raises(ValueError):
        mod.browser_gates([piece("p1")], [])


def test_duplicate_id_raises():
    with pytest.raises(ValueError):
        mod.browser_gates([piece("p1"), piece("p1")])


def test_bad_id_raises():
    with pytest.raises(ValueError):
        mod.browser_gates([piece("")])
    with pytest.raises(ValueError):
        mod.browser_gates([piece(5)])


def test_browser_gate_errors_pass_through():
    bad = piece("p1")
    bad["artifact_sha256"] = "zz"
    with pytest.raises(ValueError):
        mod.browser_gates([bad])
