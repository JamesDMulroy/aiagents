import json
import os
from pathlib import Path
import shutil
import subprocess
import time

import pytest


pytestmark = pytest.mark.skipif(
    shutil.which("pwsh") is None or shutil.which("git") is None,
    reason="pwsh and git are required",
)
ROOT = Path(__file__).resolve().parents[1]
CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)
FILES = ("bin/a.ps1", "tests/a.Tests.ps1")


def git(*args, cwd):
    return subprocess.run(
        ["git", *map(str, args)],
        cwd=cwd,
        check=True,
        capture_output=True,
        text=True,
        creationflags=CREATE_NO_WINDOW,
        timeout=120,
    )


def setup_case(tmp_path, state, removed, age_hours, failed_owns_hours):
    repo = tmp_path / "repo"
    git("init", repo, cwd=tmp_path)
    git("config", "user.name", "Test User", cwd=repo)
    git("config", "user.email", "test@example.invalid", cwd=repo)
    for name in FILES:
        path = repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("# before\n", encoding="utf-8")
    git("add", *FILES, cwd=repo)
    git("commit", "-m", "first", cwd=repo)
    git("branch", "-M", "work", cwd=repo)
    for name in FILES:
        (repo / name).write_text("# after\n", encoding="utf-8")

    queue = tmp_path / "queue"
    for folder in ("accepted", "pending", "running", "done", "failed", "held"):
        (queue / folder).mkdir(parents=True)
    settings = {"repo": str(repo), "branch": "work", "gitConfig": []}
    if failed_owns_hours is not None:
        settings["failedOwnsHours"] = failed_owns_hours
    (queue / "close.json").write_text(json.dumps(settings), encoding="utf-8")
    (queue / "accepted" / "accepted.json").write_text(
        json.dumps({"id": "accepted", "files": list(FILES)}), encoding="utf-8"
    )
    owner = {"id": "owner", "files": [FILES[0]]}
    if removed:
        owner["removed"] = True
    record = queue / state / "owner.json"
    record.write_text(json.dumps(owner), encoding="utf-8")
    written = time.time() - age_hours * 3600
    os.utime(record, (written, written))

    scripts = tmp_path / "scripts"
    scripts.mkdir()
    shutil.copyfile(ROOT / "bin" / "close-tick.ps1", scripts / "close-tick.ps1")
    (scripts / "route.ps1").write_text(
        "param($Stage, $Kind, $ConfigPath, $Out, $Not)\n"
        "@{ worker = \"stub-$Stage\"; model = 'stub'; effort = 'medium' } | ConvertTo-Json\n",
        encoding="utf-8",
    )
    (scripts / "piece.ps1").write_text(
        "param($To, $Model, $Effort, $Dir, $Files, $Check, $BriefFile, "
        "[switch]$NoAutoRetry, $ItemId)\nexit 0\n",
        encoding="utf-8",
    )
    (scripts / "item-close-hook.ps1").write_text(
        "param($QueueDir, $Settings)\n", encoding="utf-8"
    )
    return queue, scripts


def run_tick(queue, scripts):
    return subprocess.run(
        [
            "pwsh",
            "-NoProfile",
            "-NonInteractive",
            "-File",
            str(scripts / "close-tick.ps1"),
            "-QueueDir",
            str(queue),
            "-PieceScript",
            str(scripts / "piece.ps1"),
            "-RouteScript",
            str(scripts / "route.ps1"),
        ],
        capture_output=True,
        text=True,
        creationflags=CREATE_NO_WINDOW,
        timeout=120,
    )


@pytest.mark.parametrize(
    "state, removed, age_hours, failed_owns_hours, opens_ticket",
    [
        pytest.param("failed", False, 0, None, False, id="recent-failed-blocks-whole-piece"),
        pytest.param("failed", True, 0, None, True, id="removed-failed-releases-files"),
        pytest.param("failed", False, 30, None, True, id="old-failed-releases-files"),
        pytest.param("failed", False, 30, 48, False, id="configured-failed-window"),
        pytest.param("held", False, 30, None, False, id="old-held-still-owns-files"),
    ],
)
def test_close_tick_stale_owner(
    tmp_path, state, removed, age_hours, failed_owns_hours, opens_ticket
):
    queue, scripts = setup_case(tmp_path, state, removed, age_hours, failed_owns_hours)
    result = run_tick(queue, scripts)
    assert result.returncode == 0, result.stdout + result.stderr
    tickets = [
        path
        for folder in ("open", "closed", "stuck")
        for path in (queue / "closing" / folder).glob("*.json")
        if path.stem.isdigit()
    ]
    if opens_ticket:
        assert len(tickets) == 1
        ticket = json.loads(tickets[0].read_text(encoding="utf-8"))
        assert sorted(ticket["files"]) == sorted(FILES)
        assert ticket["pieces"] == ["accepted"]
    else:
        assert tickets == []
        assert "nothing to close" in result.stdout
