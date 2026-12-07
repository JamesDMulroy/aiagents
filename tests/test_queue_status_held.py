import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
import shutil
import subprocess

import pytest


ROOT = Path(__file__).parents[1]


def test_status_reports_held_push_causes(tmp_path):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("pwsh is not installed")

    queue = tmp_path / "status-queue"
    for state in ("pending", "running", "done", "accepted", "failed", "held", "slots", "logs"):
        (queue / state).mkdir(parents=True, exist_ok=True)

    def status():
        result = subprocess.run(
            [pwsh, "-NoProfile", "-File", str(ROOT / "bin" / "queue.ps1"), "status", "-Queue", str(queue)],
            capture_output=True, text=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        assert result.returncode == 0, result.stderr
        return result.stdout.splitlines()

    assert not any(line.startswith("HELD PUSHES") for line in status())

    closing = queue / "closing"
    (closing / "stuck").mkdir(parents=True)
    (closing / "exclude.txt").write_text("a.py\n\nb.py\n", encoding="utf-8")
    (closing / "stuck" / "ticket-9.json").write_text("{}", encoding="utf-8")
    (queue / "close.json").write_text(json.dumps({"repo": "X:/repo"}), encoding="utf-8")
    now = datetime.now(timezone.utc)
    for piece_id, age, removed in (("fresh", 1, False), ("old", 30, False), ("removed", 1, True)):
        path = queue / "failed" / f"{piece_id}.json"
        path.write_text(json.dumps({"id": piece_id, "files": ["a.py"], "removed": removed}), encoding="utf-8")
        stamp = (now - timedelta(hours=age)).timestamp()
        os.utime(path, (stamp, stamp))
    def event(piece_id, age):
        stamp = (now - timedelta(days=age)).strftime("%Y-%m-%dT%H:%M:%SZ")
        return f"{stamp} held piece {piece_id}: its check fails now; files kept out of the commit: a.py"
    (closing / "events.log").write_text("\n".join((event("fresh", 0), event("fresh", 0), event("old", 3))), encoding="utf-8")

    lines = status()
    headers = [line for line in lines if line.startswith("HELD PUSHES")]
    assert headers == ["HELD PUSHES X:/repo: excluded=2 stuck=1 blocked-by-failed=1 held-check=1"]
    details = lines[lines.index(headers[0]) + 1:]
    assert len([line for line in details if line.startswith("  held push ")]) == 5
    assert all(line.startswith("  held push ") for line in details[:5])
    assert any("excluded" in line and "a.py" in line for line in details)
    assert any("excluded" in line and "b.py" in line for line in details)
    assert any("stuck" in line and "ticket-9" in line for line in details)
    assert any("fresh" in line and "a.py" in line for line in details)
    assert any("held-check" in line and "fresh" in line for line in details)

    (closing / "exclude.txt").write_text("\n", encoding="utf-8")
    (closing / "stuck" / "ticket-9.json").unlink()
    (queue / "failed" / "fresh.json").unlink()
    (closing / "events.log").write_text(event("old", 3), encoding="utf-8")
    assert not any(line.startswith("HELD PUSHES") for line in status())


def test_hold_ends_when_its_files_are_committed(tmp_path):
    pwsh, git = shutil.which("pwsh"), shutil.which("git")
    if not pwsh or not git:
        pytest.skip("pwsh or git is not installed")
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    repo = tmp_path / "repo"
    repo.mkdir()
    subprocess.run([git, "-C", str(repo), "init", "-q"], check=True, creationflags=flags)
    (repo / "a.py").write_text("x = 1\n", encoding="utf-8")
    queue = tmp_path / "status-queue"
    for state in ("pending", "running", "done", "accepted", "failed", "held", "slots", "logs", "closing"):
        (queue / state).mkdir(parents=True, exist_ok=True)
    (queue / "close.json").write_text(json.dumps({"repo": repo.as_posix()}), encoding="utf-8")
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    (queue / "closing" / "events.log").write_text(
        f"{stamp} held piece one: its check fails now; files kept out of the commit: a.py\n", encoding="utf-8")

    def held():
        result = subprocess.run(
            [pwsh, "-NoProfile", "-File", str(ROOT / "bin" / "queue.ps1"), "status", "-Queue", str(queue)],
            capture_output=True, text=True, creationflags=flags,
        )
        assert result.returncode == 0, result.stderr
        return [line for line in result.stdout.splitlines() if "held-check" in line]

    assert any("one" in line for line in held())
    subprocess.run([git, "-C", str(repo), "add", "a.py"], check=True, creationflags=flags)
    subprocess.run([git, "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "a"],
                   check=True, creationflags=flags)
    assert held() == []
