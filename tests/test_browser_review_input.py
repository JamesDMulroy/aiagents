import copy
import importlib.util
from pathlib import Path

import pytest

PATH = Path(__file__).resolve().parents[1] / "bin" / "browser-review.py"
spec = importlib.util.spec_from_file_location("browser_review_input_mod", PATH)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def record(files=None, **changes):
    return {"id": "p1", "files": files or ["bin/x.py", "site/index.html"],
            **changes}


def acceptance(**changes):
    return {"id": "p1", "producer_record_sha256": "a" * 64,
            "receipt_sha256": "b" * 64, "status": "accepted", **changes}


def test_browser_input_uses_accepted_receipt_and_sorted_classifications():
    piece_record = record()
    accepted = acceptance()
    piece_before, accepted_before = copy.deepcopy(piece_record), copy.deepcopy(accepted)
    assert mod.browser_input(piece_record, accepted) == {
        "id": "p1", "artifact_sha256": "b" * 64,
        "classifications": ["backend", "page"], "qc_state": "accepted",
    }
    assert piece_record == piece_before and accepted == accepted_before


@pytest.mark.parametrize("path, expected", [
    ("a.html", "page"), ("a.htm", "page"), ("a.css", "ui"),
    ("a.scss", "ui"), ("a.svg", "ui"), ("a.png", "ui"),
    ("a.jpg", "ui"), ("a.jpeg", "ui"), ("a.webp", "ui"),
    ("a.tsx", "ui"), ("a.jsx", "ui"), ("a.vue", "ui"),
    ("a.svelte", "ui"), ("a.md", "user-facing-text"),
    ("a.txt", "user-facing-text"), ("a.rst", "user-facing-text"),
    (r"C:\work\PAGE.HTML", "page"), ("tests/notes.md", "backend"),
    ("src/main.py", "backend"),
])
def test_classify_files(path, expected):
    assert mod.classify_files([path]) == [expected]


@pytest.mark.parametrize("accepted", [None, acceptance(status="pending"),
                                       acceptance(id="other"),
                                       acceptance(receipt_sha256="bad")])
def test_unaccepted_or_invalid_acceptance_holds_without_raising(accepted):
    result = mod.browser_input(record(["index.html"]), accepted)
    assert result["qc_state"] == "not-accepted"
    assert result["artifact_sha256"] == "0" * 64
    allowed, note = mod.browser_gate(result)
    assert allowed is False and "qc-not-accepted" in note


@pytest.mark.parametrize("piece_record", [
    {"id": "", "files": ["a.py"]}, {"files": ["a.py"]},
    {"id": "p1", "files": []}, {"id": "p1", "files": "a.py"},
    {"id": "p1", "files": [""]},
])
def test_bad_queue_record_raises(piece_record):
    with pytest.raises(ValueError):
        mod.browser_input(piece_record, acceptance())


def test_real_gate_cycle():
    accepted = acceptance()
    backend = mod.browser_input(record(["src/main.py"]), accepted)
    assert mod.browser_gate(backend) == (True, "browser review not-required")
    page = mod.browser_input(record(["site/index.html"]), accepted)
    allowed, note = mod.browser_gate(page)
    assert allowed is False and "browser-review-missing" in note
    receipt = {"piece_id": "p1", "artifact_sha256": "b" * 64,
               "reviewer": "external-browser", "verdict": "accept",
               "evidence": ["reviewed page"]}
    assert mod.browser_gate(page, receipt) == (True, "browser review accepted")
