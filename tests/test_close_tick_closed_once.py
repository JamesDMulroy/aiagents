import json
import shutil
import subprocess

import pytest

pytestmark = pytest.mark.skipif(
    shutil.which("pwsh") is None or shutil.which("git") is None,
    reason="pwsh and git are required",
)
ROOT = __import__("pathlib").Path(__file__).resolve().parents[1]


def git(*args, cwd):
    return subprocess.run(
        ["git", *map(str, args)], cwd=cwd, check=True, capture_output=True, text=True
    )


def setup(tmp_path, accepted, changed, closed_lines=None):
    remote = tmp_path / "remote.git"
    repo = tmp_path / "repo"
    git("init", "--bare", remote, cwd=tmp_path)
    git("init", repo, cwd=tmp_path)
    git("config", "user.name", "Test User", cwd=repo)
    git("config", "user.email", "test@example.invalid", cwd=repo)
    (repo / "base.txt").write_text("base\n", encoding="utf-8")
    git("add", "base.txt", cwd=repo)
    git("commit", "-m", "base", cwd=repo)
    git("branch", "-M", "work", cwd=repo)
    git("remote", "add", "origin", remote, cwd=repo)
    git("push", "-u", "origin", "work", cwd=repo)
    for name, value in changed.items():
        (repo / name).write_text(value, encoding="utf-8")

    queue = tmp_path / "q"
    (queue / "accepted").mkdir(parents=True)
    for record in accepted:
        (queue / "accepted" / f"{record['id']}.json").write_text(
            json.dumps(record), encoding="utf-8"
        )
    (queue / "close.json").write_text(
        json.dumps({"repo": str(repo), "branch": "work", "remote": "origin", "stageRunner": "direct"}),
        encoding="utf-8",
    )
    if closed_lines is not None:
        closing = queue / "closing"
        closing.mkdir()
        (closing / "closed.jsonl").write_text("\n".join(closed_lines) + "\n", encoding="utf-8")
    result = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(ROOT / "bin" / "close-tick.ps1"),
         "-QueueDir", str(queue)],
        capture_output=True, text=True, timeout=120,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    return result, repo, queue


def test_closed_piece_is_not_included_again(tmp_path):
    old_line = json.dumps({"pieces": ["old"]})
    result, repo, queue = setup(
        tmp_path,
        [{"id": "old", "itemId": "OLD-1", "files": ["a.txt"]},
         {"id": "new", "itemId": "NEW-1", "files": ["a.txt"]}],
        {"a.txt": "changed\n"}, [old_line],
    )
    assert result.returncode == 0, result.stdout + result.stderr
    lines = (queue / "closing" / "closed.jsonl").read_text(encoding="utf-8").splitlines()
    closed = [json.loads(line) for line in lines]
    assert len(closed) == 2
    assert closed[-1]["pieces"] == ["new"]
    message = git("log", "-1", "--format=%B", cwd=repo).stdout
    assert "OLD-1" not in message and "old" not in message


def test_only_closed_piece_leaves_change_uncommitted(tmp_path):
    result, repo, _ = setup(
        tmp_path,
        [{"id": "old", "itemId": "OLD-1", "files": ["b.txt"]}],
        {"b.txt": "changed\n"}, [json.dumps({"pieces": ["old"]})],
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "nothing to close" in result.stdout
    assert git("rev-list", "--count", "HEAD", cwd=repo).stdout.strip() == "1"
    assert git("status", "--porcelain", cwd=repo).stdout.strip().endswith("b.txt")


def test_missing_closed_log_keeps_existing_behavior(tmp_path):
    result, _, queue = setup(
        tmp_path, [{"id": "new", "files": ["a.txt"]}], {"a.txt": "changed\n"}
    )
    assert result.returncode == 0, result.stdout + result.stderr
    closed = (queue / "closing" / "closed.jsonl").read_text(encoding="utf-8").splitlines()
    assert len(closed) == 1 and json.loads(closed[0])["pieces"] == ["new"]


def test_invalid_closed_log_line_is_skipped(tmp_path):
    result, _, queue = setup(
        tmp_path, [{"id": "new", "files": ["a.txt"]}], {"a.txt": "changed\n"}, ["not json"]
    )
    assert result.returncode == 0, result.stdout + result.stderr
    closed = (queue / "closing" / "closed.jsonl").read_text(encoding="utf-8").splitlines()
    assert len(closed) == 2 and json.loads(closed[-1])["pieces"] == ["new"]
