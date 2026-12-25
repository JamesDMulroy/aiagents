from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "bin" / "token-report.ps1"


def test_token_report_valid_groups_and_validation_contract():
    source = SOURCE.read_text(encoding="utf-8")

    match = re.search(
        r"\$validGroups\s*=\s*@\(([^)]*)\)", source, flags=re.IGNORECASE
    )
    assert match, "token-report.ps1 must define $validGroups"
    groups = re.findall(r"'([^']*)'", match.group(1))
    assert groups == ["agent", "model", "effort", "source", "role"]

    validation = re.search(
        r"if\s*\((.*?)\)\s*\{\s*throw\s+\"-By accepts:",
        source,
        flags=re.IGNORECASE | re.DOTALL,
    )
    assert validation, "token-report.ps1 must reject invalid -By groups"
    condition = validation.group(1)
    assert re.search(r"-not\s+\$groups\.Count", condition, flags=re.IGNORECASE)
    assert re.search(
        r"\$groups\s*\|\s*Where-Object\s*\{.*?-notin\s+\$validGroups",
        condition,
        flags=re.IGNORECASE | re.DOTALL,
    )
