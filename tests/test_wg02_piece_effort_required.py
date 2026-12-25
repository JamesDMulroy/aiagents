from pathlib import Path
import re


SOURCE = Path(__file__).resolve().parents[1] / "bin" / "piece.ps1"


def test_cj_and_cf_require_explicit_effort_with_allowed_values():
    source = SOURCE.read_text(encoding="utf-8")

    refusal = re.search(
        r"if\s*\(\s*\$To\s+-in\s+'cj'\s*,\s*'cf'\s*-and\s*"
        r"\(\s*-not\s*\$PSBoundParameters\.ContainsKey\('Effort'\)\s*"
        r"-or\s*-not\s*\$Effort\s*\)\s*\)\s*\{\s*"
        r"Refuse\s+(['\"])(.*?)\1\s*\}",
        source,
        re.IGNORECASE | re.DOTALL,
    )

    assert refusal, "cj and cf must refuse when -Effort is missing or empty"
    message = refusal.group(2)
    assert "-Effort" in message
    assert "minimal|low|medium|high|xhigh" in message
