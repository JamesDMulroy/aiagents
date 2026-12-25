from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_oc_run_declares_list_usage_and_json_switches():
    script = (ROOT / "bin" / "oc-run.ps1").read_text(encoding="utf-8")

    for switch_name in ("Json", "List", "Usage"):
        assert re.search(rf"\[switch\]\s*\${switch_name}\b", script)


def test_ai_routing_documents_usage_and_list_commands():
    guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert "oc-run.ps1 -Usage" in guide
    assert "oc-run.ps1 -List" in guide
