from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "src" / "usage.ps1"


def _converter_body() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(
        r"function ConvertFrom-CodexRateLimits\b(?P<body>.*?)(?=\nfunction |\Z)",
        source,
        re.DOTALL,
    )
    assert match, "ConvertFrom-CodexRateLimits was not found"
    return match.group("body")


def test_codex_rate_limit_output_shape_and_label():
    body = _converter_body()
    properties = re.search(
        r"\$rows \+= \[pscustomobject\]@\{(?P<object>.*?)\n\s*\}",
        body,
        re.DOTALL,
    )
    assert properties, "rate-limit output object was not found"
    output = properties.group("object")

    for name in (
        "Provider",
        "Pool",
        "Model",
        "UsedPct",
        "Window",
        "ResetsAt",
        "Plan",
        "Note",
    ):
        assert re.search(rf"^\s*{name}\s*=", output, re.MULTILINE), (
            f"rate-limit output is missing {name}"
        )

    assert re.search(r"^\s*Provider\s*=\s*\$Label\s*$", output, re.MULTILINE)
