import json
import subprocess
from pathlib import Path


SOURCE = Path(__file__).parents[1] / "src" / "schedule.ps1"


def _parse_at(text: str, now: str):
    command = f"""
. '{SOURCE}';
$now = [datetime]::Parse('{now}', [cultureinfo]::InvariantCulture);
try {{
    $result = _ai-parse-at -Text '{text}' -Now $now;
    [pscustomobject]@{{ ok = $true; value = $result.ToString('o') }} | ConvertTo-Json -Compress
}} catch {{
    [pscustomobject]@{{ ok = $false; error = $_.Exception.Message }} | ConvertTo-Json -Compress
}}
"""
    completed = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-Command", command],
        check=True,
        capture_output=True,
        text=True,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    return json.loads(completed.stdout)


def test_parse_at_tomorrow_hhmm_and_rollover():
    now = "2026-11-27T14:30:00"

    tomorrow = _parse_at("tomorrow 07:05", now)
    assert tomorrow["ok"]
    assert tomorrow["value"].startswith("2026-11-28T07:05:00")

    assert not _parse_at("tomorrow 24:00", now)["ok"]
    assert not _parse_at("tomorrow 12:60", now)["ok"]

    at_or_before_now = _parse_at("14:30", now)
    assert at_or_before_now["ok"]
    assert at_or_before_now["value"].startswith("2026-11-28T14:30:00")
