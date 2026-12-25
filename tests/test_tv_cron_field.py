from pathlib import Path
import re


SOURCE = (Path(__file__).parents[1] / "src" / "schedule.ps1").read_text(encoding="utf-8")


def _cron_parser_source() -> str:
    match = re.search(
        r"function\s+_ai-cron-parse-field\b(?P<body>.*?)(?=\nfunction\s+|\nSet-Alias\s)",
        SOURCE,
        re.DOTALL,
    )
    assert match, "_ai-cron-parse-field source is missing"
    return match.group("body")


def test_cron_field_parser_step_and_lower_bound_guards():
    body = _cron_parser_source()
    assert re.search(r"\$part\s+-match\s+'\^\(\.\*\)/\(\\d\+\)\$'", body)
    assert re.search(r"if\s*\(\$step\s+-lt\s+1\).*?bad cron step", body, re.DOTALL)
    assert re.search(r"\$lo\s+-lt\s+\$Min", body)
