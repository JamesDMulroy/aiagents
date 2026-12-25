from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "bin" / "opencode-launch.ps1"


def _oc_run_body() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(r"function oc-run\s*\{(?P<body>.*?)(?=\n\s*function |\Z)", source, re.S)
    assert match, "oc-run function is missing"
    return match.group("body")


def test_oc_run_initializes_standalone_archived_auto_model_command() -> None:
    body = _oc_run_body()

    assert re.search(
        r"\$a\s*=\s*@\(\s*['\"]run['\"]\s*,\s*['\"]--standalone['\"]\s*,"
        r"\s*['\"]--archived['\"]\s*,\s*['\"]--auto['\"]\s*,"
        r"\s*['\"]-m['\"]\s*,\s*\$m\s*\)",
        body,
    )


def test_oc_run_conditionally_adds_session_title_and_json_format() -> None:
    body = _oc_run_body()

    assert re.search(r"if\s*\(\s*\$Session\s*\)\s*\{[^}]*\$a\s*\+=\s*@\([^}]*['\"]--session['\"]", body, re.S)
    assert re.search(r"if\s*\(\s*\$Title\s*\)\s*\{[^}]*\$a\s*\+=\s*@\([^}]*['\"]--title['\"]", body, re.S)
    assert re.search(r"if\s*\(\s*\$Json\s*\)\s*\{[^}]*\$a\s*\+=\s*@\([^}]*['\"]--format['\"]\s*,\s*['\"]json['\"]", body, re.S)
