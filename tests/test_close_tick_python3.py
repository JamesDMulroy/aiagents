import json
import shutil
import subprocess

import pytest


pytestmark = pytest.mark.skipif(
    __import__("os").name != "nt"
    or shutil.which("pwsh") is None
    or shutil.which("git") is None,
    reason="Windows, pwsh and git are required",
)
ROOT = __import__("pathlib").Path(__file__).resolve().parents[1]


def git(*args, cwd):
    return subprocess.run(
        ["git", *map(str, args)], cwd=cwd, check=True,
        capture_output=True, text=True,
    )


def run_close(tmp_path, check):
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
    piece = {
        "id": "p1", "itemId": "H3", "files": ["a.txt"], "check": check,
    }
    (queue / "accepted" / "p1.json").write_text(
        json.dumps(piece), encoding="utf-8"
    )
    close = {
        "repo": str(repo), "branch": "work", "remote": "origin",
        "stageRunner": "direct",
    }
    (queue / "close.json").write_text(json.dumps(close), encoding="utf-8")
    piece_script = tmp_path / "fake-piece.ps1"
    piece_script.write_text("exit 1\n", encoding="utf-8")
    result = subprocess.run(
        [
            "pwsh", "-NoProfile", "-File", str(ROOT / "bin" / "close-tick.ps1"),
            "-QueueDir", str(queue), "-PieceScript", str(piece_script),
        ],
        capture_output=True, text=True, timeout=120,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    events = queue / "closing" / "events.log"
    event_text = events.read_text(encoding="utf-8") if events.exists() else ""
    files = git("ls-tree", "-r", "--name-only", "work", cwd=remote)
    return result, event_text, files.stdout.splitlines()


def test_close_tick_retries_python3_check_on_windows(tmp_path):
    result, events, files = run_close(
        tmp_path, 'python3 -c "import sys; sys.exit(0)"'
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "a.txt" in files
    assert "held piece" not in events


def test_close_tick_keeps_real_python3_failure_held(tmp_path):
    result, events, files = run_close(
        tmp_path, 'python3 -c "import sys; sys.exit(1)"'
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "held piece" in events
    assert "a.txt" not in files


def test_close_tick_python_check_behaves_as_before(tmp_path):
    result, events, files = run_close(
        tmp_path, 'python -c "import sys; sys.exit(0)"'
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "a.txt" in files
    assert "held piece" not in events


def test_close_tick_python3_in_argument_is_not_command_rewrite(tmp_path):
    result, events, files = run_close(
        tmp_path, 'python -c "print(1) # python3"'
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "a.txt" in files
    assert "held piece" not in events
