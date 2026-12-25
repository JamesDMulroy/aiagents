import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_routing_guide_documents_low_cost_level_one_choices():
    guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8").lower()

    assert "read, list, grep, validate, check a fact" in guide
    assert "boilerplate, docs, ui markup, copy edits" in guide
    assert "jimmy / glm-flash" in guide
    assert "gpt-reserve, low" in guide
    assert "haiku 5.5, low" in guide


def test_default_routing_level_one_is_docs_markup_fixtures_at_low_effort():
    config = json.loads(
        (ROOT / "config" / "routing.default.json").read_text(encoding="utf-8")
    )

    assert config["levels"]["1"]["what"] == "docs, markup, fixtures"
    assert config["levels"]["1"]["effort"] == "low"
