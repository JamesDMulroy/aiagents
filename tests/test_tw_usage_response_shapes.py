import json
import subprocess
from pathlib import Path


ROOT = Path(__file__).parents[1]
USAGE_PS1 = ROOT / "src" / "usage.ps1"


def _parse(result):
    payload = json.dumps(result)
    command = (
        f'. "{USAGE_PS1}"; '
        f'ConvertFrom-CodexRateLimits -Result (\'{payload}\' | ConvertFrom-Json) '
        "-Label codex | ConvertTo-Json -Compress"
    )
    completed = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-Command", command],
        cwd=ROOT,
        check=True,
        capture_output=True,
        text=True,
    )
    parsed = json.loads(completed.stdout) if completed.stdout.strip() else []
    return parsed if isinstance(parsed, list) else [parsed]


def _pool():
    return {
        "limitId": "codex",
        "limitName": "codex",
        "primary": {"usedPercent": 25, "windowDurationMins": 300, "resetsAt": 0},
    }


def test_codex_rate_limit_response_shapes_are_supported():
    pool = _pool()
    shapes = [
        {"rateLimitsByLimitId": {"codex": pool}},
        {"rateLimits": [pool]},
        pool,
    ]

    for result in shapes:
        rows = _parse(result)
        assert len(rows) == 1
        assert rows[0]["UsedPct"] == 25


def test_codex_rate_limit_missing_result_returns_empty_array():
    assert _parse(None) == []
