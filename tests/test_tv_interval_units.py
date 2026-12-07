import json
import os
import subprocess
from pathlib import Path


def _parse_intervals(values):
    schedule = Path(__file__).parents[1] / "src" / "schedule.ps1"
    command = (
        f". '{schedule}'; "
        "$values = @(" + ",".join(f"'{value}'" for value in values) + "); "
        "$values | ForEach-Object { _ai-parse-interval $_ } | ConvertTo-Json -Compress"
    )
    startupinfo = subprocess.STARTUPINFO()
    startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startupinfo.wShowWindow = 0
    result = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-Command", command],
        check=True,
        capture_output=True,
        text=True,
        env={**os.environ, "AIAGENTS_SILENT": "1"},
        startupinfo=startupinfo,
        creationflags=subprocess.CREATE_NO_WINDOW,
    )
    parsed = json.loads(result.stdout)
    return parsed if isinstance(parsed, list) else [parsed]


def test_parse_interval_units_and_bare_seconds():
    values = ["7", "30s", "2m", "3h", "4d"]
    assert _parse_intervals(values) == [7, 30, 120, 10800, 345600]
