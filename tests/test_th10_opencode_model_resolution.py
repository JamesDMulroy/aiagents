from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "bin" / "opencode-launch.ps1"


def test_resolve_oc_model_enforces_go_model_resolution_policy():
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(
        r"function Resolve-OcModel\s*\{(?P<body>.*?)\n\}",
        source,
        re.DOTALL,
    )

    assert match is not None
    body = match.group("body")

    assert re.search(r"-replace\s+'\^opencode-go/'", body)
    assert re.search(r"\$n\s+-like\s+'opencode/\*'", body)
    assert re.search(r"pay-as-you-go", body, re.IGNORECASE)
    assert 'return "opencode-go/$($hit.Id)"' in body
    assert re.search(
        r"if\s*\(\$n\s+-match\s+'\^\[a-z0-9\]\[a-z0-9\.\\-\]\+\$'\)\s*\{\s*"
        r'return "opencode-go/\$n"',
        body,
    )
