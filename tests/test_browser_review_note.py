import importlib.util
from pathlib import Path

import pytest

PATH = Path(__file__).resolve().parents[1] / "bin" / "browser-review.py"
spec = importlib.util.spec_from_file_location("browser_review_note_under_test", PATH)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def test_ready_not_required_has_no_reasons():
    assessment = {
        "state": "ready",
        "browser_review": {"required": False, "state": "not-required", "evidence": []},
        "reasons": [],
    }
    assert module.format_browser_note(assessment) == "browser review not-required"


def test_held_lists_reasons():
    assessment = {
        "state": "held",
        "browser_review": {"required": True, "state": "missing", "evidence": []},
        "reasons": ["qc-not-accepted", "browser-review-missing"],
    }
    assert (
        module.format_browser_note(assessment)
        == "browser review missing - held: qc-not-accepted, browser-review-missing"
    )


def test_list_raises():
    with pytest.raises(ValueError):
        module.format_browser_note([])


def test_missing_browser_review_raises():
    with pytest.raises(ValueError):
        module.format_browser_note({"state": "ready", "reasons": []})


def test_non_string_state_raises():
    with pytest.raises(ValueError):
        module.format_browser_note({"browser_review": {"state": 5}, "reasons": []})
