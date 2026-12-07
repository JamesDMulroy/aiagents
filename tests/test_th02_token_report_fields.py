from pathlib import Path
import re


def test_usage_row_mapping_contains_token_report_fields():
    source = (Path(__file__).parents[1] / "bin" / "token-report.ps1").read_text()
    mapping = re.search(
        r"\$rows\s*\+=\s*\[pscustomobject\]@\{(?P<body>[^}]+)\}",
        source,
    )

    assert mapping is not None, "usage row mapping not found"
    fields = set(re.findall(r"(?<![\w-])([A-Za-z_][A-Za-z0-9_]*)\s*=", mapping.group("body")))
    assert fields >= {
        "at",
        "source",
        "agent",
        "model",
        "effort",
        "role",
        "job",
        "in",
        "cached",
        "out",
        "reasoning",
        "total",
        "secs",
        "result",
    }
