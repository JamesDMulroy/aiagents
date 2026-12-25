from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_token_report_declares_json_switch_and_serializes_json():
    script = (ROOT / "bin" / "token-report.ps1").read_text(encoding="utf-8")

    assert "[switch]$Json" in script
    assert "if ($Json)" in script
    assert "ConvertTo-Json" in script


def test_oc_usage_docs_describe_json_output():
    docs = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert "oc-run.ps1 -Usage" in docs
    assert "-Json" in docs
    assert "machine-readable output" in docs.lower()
