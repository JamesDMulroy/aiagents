from pathlib import Path
import re


SOURCE = (Path(__file__).parents[1] / "src" / "extras.ps1").read_text()


def _interval_function_source():
    match = re.search(
        r"function\s+_ai-extras-secs\s*\{(?P<body>.*?)\n\}",
        SOURCE,
        re.DOTALL,
    )
    assert match, "_ai-extras-secs function not found"
    return match.group("body")


def test_tw07_extras_interval_regex_accepts_decimal_value_and_suffix():
    body = _interval_function_source()
    assert "-match '^(\\d+(?:\\.\\d+)?)\\s*([smhd]?)$'" in body


def test_tw07_extras_interval_suffix_switch_maps_seconds():
    body = _interval_function_source()
    assert re.search(r"'s'\s*\{\s*return\s+\$n\s*\}", body)
    assert re.search(r"'m'\s*\{\s*return\s+\$n\s*\*\s*60\s*\}", body)
    assert re.search(r"'h'\s*\{\s*return\s+\$n\s*\*\s*3600\s*\}", body)
    assert re.search(r"'d'\s*\{\s*return\s+\$n\s*\*\s*86400\s*\}", body)
