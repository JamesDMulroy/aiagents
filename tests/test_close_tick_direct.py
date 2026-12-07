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


def test_close_tick_direct_runs_stages_without_piece(tmp_path):
    remote = tmp_path / "remote.git"
    repo = tmp_path / "repo"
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
    (repo / "a.txt").write_text("a\n", encoding="utf-8")

    queue = tmp_path / "q"
    (queue / "accepted").mkdir(parents=True)
    (queue / "accepted" / "p1.json").write_text(
        json.dumps({"id": "p1", "itemId": "H3", "files": ["a.txt"], "check": ""}),
        encoding="utf-8",
    )
    (queue / "close.json").write_text(
        json.dumps({"repo": str(repo), "branch": "work", "remote": "origin", "stageRunner": "direct"}),
        encoding="utf-8",
    )
    piece = tmp_path / "fake-piece.ps1"
    piece.write_text(
        "Set-Content -LiteralPath (Join-Path $PSScriptRoot 'piece-called.txt') -Value called; exit 1\n",
        encoding="utf-8",
    )
    result = subprocess.run(
        ["pwsh", "-NoProfile", "-File", str(ROOT / "bin" / "close-tick.ps1"),
         "-QueueDir", str(queue), "-PieceScript", str(piece)],
        capture_output=True, text=True, timeout=120,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )

    assert result.returncode == 0, result.stdout + result.stderr
    assert "a.txt" in git("ls-tree", "-r", "--name-only", "work", cwd=remote).stdout.splitlines()
    lines = (queue / "closing" / "closed.jsonl").read_text(encoding="utf-8").splitlines()
    assert len(lines) == 1
    closed = json.loads(lines[0])
    assert closed["push"] == "direct" and closed["verify"] == "direct"
    assert not (tmp_path / "piece-called.txt").exists()
    assert not list((queue / "closing" / "open").glob("*.brief.md"))
    assert not list((queue / "closing" / "open").glob("*.request.json"))
