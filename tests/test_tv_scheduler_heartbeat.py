from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "src" / "scheduler.ps1"


def _scheduler_running_body() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(
        r"function\s+Test-AiSchedulerRunning\s*\{(?P<body>.*?)\n\}",
        source,
        re.DOTALL,
    )
    assert match, "Test-AiSchedulerRunning is missing"
    return match.group("body")


def test_scheduler_heartbeat_uses_script_path_and_missing_file_returns_false():
    body = _scheduler_running_body()

    assert "$script:AiSchedHeartbeat" in body
    assert re.search(
        r"if\s*\(\s*-not\s*\(\s*Test-Path\s+-LiteralPath\s+\$script:AiSchedHeartbeat\s*\)\s*\)\s*\{\s*return\s+\$false",
        body,
        re.DOTALL,
    )


def test_scheduler_heartbeat_requires_forty_second_freshness_and_catches_errors():
    body = _scheduler_running_body()

    assert re.search(r"TotalSeconds\s*-lt\s*40", body)
    assert re.search(r"catch\s*\{\s*return\s+\$false\s*\}", body, re.DOTALL)
