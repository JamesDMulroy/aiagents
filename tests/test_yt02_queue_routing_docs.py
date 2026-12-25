import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_queue_guide_documents_default_routing_levels():
    guide = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")
    config = json.loads(
        (ROOT / "config" / "routing.default.json").read_text(encoding="utf-8")
    )
    source = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")

    assert "config\\routing.default.json" in source
    assert "routing.default.json" in guide
    for level in ("1", "2", "3"):
        assert f"| {level} |" in guide
        assert config["levels"][level]["what"] in guide
