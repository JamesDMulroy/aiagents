from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "src" / "schedule.ps1"


def _source() -> str:
    return SOURCE.read_text(encoding="utf-8-sig")


def _hashtable(name: str) -> str:
    match = re.search(
        rf"\$script:{name}\s*=\s*@\{{(?P<body>.*?)\}}",
        _source(),
        re.DOTALL,
    )
    assert match, f"missing $script:{name}"
    return match.group("body")


def test_cron_month_names_map_jan_and_dec() -> None:
    body = _hashtable("AiCronMonthNames")
    assert re.search(r"\bJAN\s*=\s*1\b", body)
    assert re.search(r"\bDEC\s*=\s*12\b", body)


def test_cron_day_names_map_sun_and_sat() -> None:
    body = _hashtable("AiCronDayNames")
    assert re.search(r"\bSUN\s*=\s*0\b", body)
    assert re.search(r"\bSAT\s*=\s*6\b", body)


def test_cron_name_lookup_uses_to_upper_invariant() -> None:
    assert ".ToUpperInvariant()" in _source()
