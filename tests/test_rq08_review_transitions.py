from pathlib import Path


ROOT = Path(__file__).parents[1]


def test_guide_names_the_review_transitions():
    guide = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    assert "`done` to `accepted` with `accept`" in guide
    assert "back to `pending` with `reject`" in guide
