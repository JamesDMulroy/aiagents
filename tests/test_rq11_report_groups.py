from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_token_report_declares_all_valid_group_dimensions():
    script = (ROOT / "bin" / "token-report.ps1").read_text(encoding="utf-8")
    expected = "@('agent','model','effort','source','role')"
    assert expected in script


def test_routing_docs_describe_usage_reporting_by_group_dimensions():
    docs = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")
    assert "Token efficiency and exact model/effort selection" in docs
    assert "agents, models, effort levels, sources or roles" in docs
