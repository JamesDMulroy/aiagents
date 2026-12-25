"""Integration checks for queue.ps1's watch exit contract."""

import json
import os
from pathlib import Path
import shutil
import subprocess

import pytest


ROOT = Path(__file__).resolve().parents[1]
QUEUE_SCRIPT = ROOT / "bin" / "queue.ps1"
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
PWSH = shutil.which("pwsh")
pytestmark = pytest.mark.skipif(PWSH is None, reason="PowerShell 7 is required")


def run_watch(queue: Path, *arguments: str, timeout: int = 45):
    local_app_data = queue.parent / "localappdata"
    local_app_data.mkdir(parents=True, exist_ok=True)
    environment = os.environ.copy()
    environment["LOCALAPPDATA"] = str(local_app_data)
    return subprocess.run(
        [PWSH, "-NoProfile", "-NonInteractive", "-File", str(QUEUE_SCRIPT),
         "watch", "-Queue", str(queue), *arguments],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=timeout,
        creationflags=NO_WINDOW,
        env=environment,
        check=False,
    )


@pytest.fixture
def queue_dir(tmp_path):
    return tmp_path / "queue"


def test_once_returns_zero_and_json(queue_dir):
    result = run_watch(queue_dir, "-Once")

    assert result.returncode == 0, result.stderr
    lines = [line for line in result.stdout.splitlines() if line.strip()]
    assert len(lines) == 1
    payload = json.loads(lines[0])
    assert payload["queue"] == str(queue_dir)
    assert isinstance(payload["reasons"], list)


def test_ready_pending_work_without_slot_exits_noslot_10(queue_dir):
    pending = queue_dir / "pending"
    pending.mkdir(parents=True)
    # A Run piece is ready without a worker slot; watch only needs its persisted
    # queue representation to calculate the noslot signal.
    (pending / "ready.json").write_text(
        json.dumps({"id": "ready", "seq": 1, "priority": 50, "run": "true"}),
        encoding="utf-8",
    )

    result = run_watch(queue_dir)

    assert result.returncode == 10, result.stderr
    payload = json.loads(result.stdout.strip())
    assert "noslot" in payload["reasons"]


def test_empty_queue_timeout_returns_quiet_zero(queue_dir):
    # The implementation exposes only a whole-minute deadline and has no clock
    # injection. Keep every signal ignored and exercise its real one-minute
    # timeout boundary rather than substituting a fake clock.
    result = run_watch(
        queue_dir,
        "-Ignore", "low,starved,review,failed,held,dead,stalled,noslot",
        "-TimeoutMinutes", "1",
        "-PollSeconds", "1",
        timeout=110,
    )

    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "quiet"
