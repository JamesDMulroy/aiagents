from pathlib import Path
import re


def test_browser_review_document_matches_queue_gate_code():
    document = Path(__file__).resolve().parents[1] / "docs" / "BROWSER-REVIEW.md"
    text = document.read_text(encoding="utf-8")

    assert "classify-changes" not in text
    assert "classify_files" in text
    assert "browserGate" in text
    assert "browser/<id>.json" in text
    assert "receipt_sha256" in text


def test_rejected_browser_review_sentences_are_fixed():
    document = Path(__file__).resolve().parents[1] / "docs" / "BROWSER-REVIEW.md"
    text = re.sub(r"\s+", " ", document.read_text(encoding="utf-8"))

    assert (
        "A file name with no dot has no suffix, so a file named `html` "
        "is `backend`."
    ) in text
    assert "Each close step runs the gate again." in text
    assert (
        "once the receipt at `<queue>/browser/<id>.json` has verdict `accept` "
        "and the same `artifact_sha256`"
    ) in text
    assert "The piece is taken at the next close step once the browser receipt is there." not in text


def test_queue_close_requires_an_accepted_matching_browser_receipt():
    document = Path(__file__).resolve().parents[1] / "docs" / "BROWSER-REVIEW.md"
    text = re.sub(r"\s+", " ", document.read_text(encoding="utf-8"))

    assert "Each close step runs the gate again." in text
    assert "has verdict `accept` and the same `artifact_sha256`" in text
    assert "The piece is taken at the next close step once the browser receipt is there." not in text


def test_close_step_requires_matching_browser_receipt():
    document = Path(__file__).resolve().parents[1] / "docs" / "BROWSER-REVIEW.md"
    text = re.sub(r"\s+", " ", document.read_text(encoding="utf-8"))

    assert "Each close step runs the gate again." in text
    sentence_start = text.index("has verdict")
    sentence_end = text.index(".", sentence_start)
    assert "artifact_sha256" in text[sentence_start:sentence_end]
    assert "The piece is taken at the next close step once the browser receipt is there." not in text


def test_queue_gate_reruns_and_states_verdict_before_artifact_in_same_sentence():
    document = Path(__file__).resolve().parents[1] / "docs" / "BROWSER-REVIEW.md"
    text = re.sub(r"\s+", " ", document.read_text(encoding="utf-8"))

    assert "Each close step runs the gate again." in text
    assert re.search(r"has verdict\b[^.!?]*\bartifact_sha256\b", text)
    assert "The piece is taken at the next close step once the browser receipt is there." not in text
