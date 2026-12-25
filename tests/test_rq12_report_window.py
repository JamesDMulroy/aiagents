from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_token_report_defaults_to_seven_days_and_docs_match():
    script = (ROOT / "bin" / "token-report.ps1").read_text(encoding="utf-8")
    docs = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    assert re.search(r"\[string\]\$Since\s*=\s*['\"]7d['\"]", script)
    assert re.search(r"token-report\.ps1\s+-Since\s+7d\b", docs)
