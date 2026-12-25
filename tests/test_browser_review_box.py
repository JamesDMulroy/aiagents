import importlib.util
from pathlib import Path

import pytest

SHA = "a" * 64


def load(tmp_path):
    source = Path(__file__).resolve().parent.parent / "bin" / "browser-review.py"
    spec = importlib.util.spec_from_file_location(
        "browser_review_box_" + tmp_path.name, source
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def piece(kinds):
    return {
        "id": "p",
        "artifact_sha256": SHA,
        "classifications": kinds,
        "qc_state": "accepted",
    }


def receipt(verdict="accept"):
    return {
        "piece_id": "p",
        "artifact_sha256": SHA,
        "reviewer": "external-browser",
        "verdict": verdict,
        "evidence": ["shot1"],
    }


def test_accepted_is_true(tmp_path):
    mod = load(tmp_path)
    assessment = mod.assess_browser_review(piece(["page"]), receipt())
    assert mod.browser_box(assessment) is True


def test_backend_is_true(tmp_path):
    mod = load(tmp_path)
    assessment = mod.assess_browser_review(piece(["backend"]), None)
    assert mod.browser_box(assessment) is True


def test_missing_receipt_is_false(tmp_path):
    mod = load(tmp_path)
    assessment = mod.assess_browser_review(piece(["page"]), None)
    assert mod.browser_box(assessment) is False


def test_rejected_is_false(tmp_path):
    mod = load(tmp_path)
    assessment = mod.assess_browser_review(piece(["page"]), receipt("reject"))
    assert mod.browser_box(assessment) is False


def test_invalid_receipt_is_false(tmp_path):
    mod = load(tmp_path)
    assessment = mod.assess_browser_review(piece(["page"]), "bad")
    assert mod.browser_box(assessment) is False


def test_non_mapping_raises(tmp_path):
    mod = load(tmp_path)
    with pytest.raises(ValueError):
        mod.browser_box(None)


def test_missing_state_raises(tmp_path):
    mod = load(tmp_path)
    with pytest.raises(ValueError):
        mod.browser_box({"browser_review": {}})
