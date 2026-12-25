"""A held close candidate is reconsidered on every scheduler tick."""
import json
import shutil
import subprocess
from pathlib import Path

import pytest


pytestmark = pytest.mark.skipif(
    shutil.which("pwsh") is None or shutil.which("git") is None,
    reason="pwsh and git are required",
)
ROOT = Path(__file__).resolve().parents[1]


def git(*args, cwd):
    return subprocess.run(
        ["git", *map(str, args)], cwd=cwd, check=True, capture_output=True, text=True
    )


def build(tmp_path, pieces):
    remote, repo, queue = tmp_path / "remote.git", tmp_path / "repo", tmp_path / "q"
    git("init", "--bare", remote, cwd=tmp_path)
    git("init", repo, cwd=tmp_path)
    git("config", "user.name", "Test User", cwd=repo)
    git("config", "user.email", "test@example.invalid", cwd=repo)
    (repo / "first.txt").write_text("first\n", encoding="utf-8")
    git("add", "first.txt", cwd=repo)
    git("commit", "-m", "first", cwd=repo)
    git("branch", "-M", "work", cwd=repo)
    git("remote", "add", "origin", remote, cwd=repo)
    git("push", "-u", "origin", "work", cwd=repo)
    (queue / "accepted").mkdir(parents=True)
    (queue / "acceptance").mkdir()
    for piece in pieces:
        for name in piece["files"]:
            path = repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(piece["id"] + "\n", encoding="utf-8")
        record = {
            "itemId": "H3",
            "check": "",
            "dir": str(repo),
            "briefFile": "brief.md",
            "classifications": piece.get("classifications", ["ui"]),
            **piece,
        }
        (queue / "accepted" / (piece["id"] + ".json")).write_text(
            json.dumps(record), encoding="utf-8"
        )
        acceptance = {"id": piece["id"], "status": "accepted", "receipt_sha256": "a" * 64}
        (queue / "acceptance" / (piece["id"] + ".json")).write_text(
            json.dumps(acceptance), encoding="utf-8"
        )
    settings = {
        "repo": str(repo),
        "branch": "work",
        "remote": "origin",
        "stageRunner": "direct",
        "browserGate": True,
    }
    (queue / "close.json").write_text(json.dumps(settings), encoding="utf-8")
    return remote, queue


def tick(queue):
    return subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(ROOT / "bin" / "close-tick.ps1"), "-QueueDir", str(queue)],
        capture_output=True,
        text=True,
        timeout=180,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )


def pushed(remote):
    return set(git("ls-tree", "-r", "--name-only", "work", cwd=remote).stdout.splitlines())


def event_lines(queue, phrase="held piece"):
    path = queue / "closing" / "events.log"
    if not path.exists():
        return []
    return [line for line in path.read_text(encoding="utf-8").splitlines() if phrase in line]


def test_held_piece_not_excluded(tmp_path):
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["docs/a.md"]}])
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "docs/a.md" not in pushed(remote)
    excluded = queue / "closing" / "exclude.txt"
    assert not excluded.exists() or "docs/a.md" not in excluded.read_text(encoding="utf-8")
    assert len(event_lines(queue)) == 1


def test_held_event_once(tmp_path):
    _, queue = build(tmp_path, [{"id": "p1", "files": ["docs/a.md"]}])
    for _ in range(2):
        result = tick(queue)
        assert result.returncode == 0, result.stdout + result.stderr
    assert len(event_lines(queue)) == 1


def test_gated_again_and_committed(tmp_path):
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["docs/a.md"]}])
    first = tick(queue)
    assert first.returncode == 0, first.stdout + first.stderr
    acceptance = json.loads((queue / "acceptance" / "p1.json").read_text(encoding="utf-8"))
    (queue / "browser").mkdir()
    receipt = {
        "piece_id": "p1",
        "artifact_sha256": acceptance["receipt_sha256"],
        "reviewer": "external-browser",
        "verdict": "accept",
        "evidence": ["shot-1"],
    }
    (queue / "browser" / "p1.json").write_text(json.dumps(receipt), encoding="utf-8")
    second = tick(queue)
    assert second.returncode == 0, second.stdout + second.stderr
    assert "docs/a.md" in pushed(remote)
    assert len(event_lines(queue)) == 1


@pytest.mark.parametrize("ids", [("pA", "pB"), ("pB", "pA")])
def test_no_partial_commit(tmp_path, ids):
    held_id, passing_id = ids
    pieces = [
        {"id": held_id, "files": ["docs/a.md", "bin/x.py"], "classifications": ["ui"]},
        {
            "id": passing_id,
            "files": ["bin/x.py", "bin/y.py"],
            "classifications": ["backend"],
            "check": 'python -c "import sys; sys.exit(0)"',
        },
    ]
    remote, queue = build(tmp_path, pieces)
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr
    assert not {"docs/a.md", "bin/x.py", "bin/y.py"} & pushed(remote)


def test_failing_check_not_excluded(tmp_path):
    remote, queue = build(
        tmp_path,
        [
            {
                "id": "p1",
                "files": ["bin/x.py"],
                "classifications": ["backend"],
                "check": 'python -c "import sys; sys.exit(1)"',
            }
        ],
    )
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "bin/x.py" not in pushed(remote)
    excluded = queue / "closing" / "exclude.txt"
    assert not excluded.exists() or "bin/x.py" not in excluded.read_text(encoding="utf-8")
    assert len(event_lines(queue)) == 1
