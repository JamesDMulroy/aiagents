from pathlib import Path


def test_outside_review_docs_name_the_real_classifier():
    docs = Path(__file__).resolve().parents[1] / "docs"
    for name in ("OUTSIDE-REVIEW.md", "OUTSIDE-REVIEW-SETUP.md"):
        text = (docs / name).read_text(encoding="utf-8")
        assert "classify-changes" not in text
        assert "classify_files" in text

    setup = (docs / "OUTSIDE-REVIEW-SETUP.md").read_text(encoding="utf-8")
    assert "only documentation or tests skip" not in setup


def test_outside_review_docs_name_only_files_that_exist():
    import re

    root = Path(__file__).resolve().parents[1]
    for name in ("OUTSIDE-REVIEW.md", "OUTSIDE-REVIEW-SETUP.md", "BROWSER-REVIEW.md"):
        text = (root / "docs" / name).read_text(encoding="utf-8")
        for path in set(re.findall(r"(?:bin|docs)/[A-Za-z0-9_.-]+\.(?:py|ps1|md)", text)):
            assert (root / path).is_file(), f"{name} names {path}, which does not exist"
