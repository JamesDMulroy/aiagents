"""The close step asks the browser gate and removes a closed piece's folders."""
import json
import shutil
import subprocess

import pytest


pytestmark = pytest.mark.skipif(
    shutil.which("pwsh") is None or shutil.which("git") is None,
    reason="pwsh and git are required",
)
ROOT = __import__("pathlib").Path(__file__).resolve().parents[1]
FAKE = (
    "import json, sys\n"
    "from pathlib import Path\n"
    "here = Path(__file__).parent\n"
    "with (here / 'calls.jsonl').open('a', encoding='utf-8') as out:\n"
    "    out.write(json.dumps(sys.argv[1:]) + '\\n')\n"
    "sys.exit(int((here / 'code.txt').read_text()) if (here / 'code.txt').exists() else 0)\n"
)


def git(*args, cwd):
    return subprocess.run(
        ["git", *map(str, args)], cwd=cwd, check=True, capture_output=True, text=True
    )


def build(tmp_path, pieces, settings):
    """Make a repository, its remote and a queue folder holding accepted pieces."""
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
    for piece in pieces:
        for name in piece["files"]:
            (repo / name).write_text(piece["id"] + "\n", encoding="utf-8")
        record = {"itemId": "H3", "check": "", "dir": str(repo), "briefFile": "brief.md", **piece}
        (queue / "accepted" / (piece["id"] + ".json")).write_text(json.dumps(record), encoding="utf-8")
        accepted = {"id": piece["id"], "status": "accepted", "receipt_sha256": "a" * 64}
        (queue / "acceptance").mkdir(exist_ok=True)
        (queue / "acceptance" / (piece["id"] + ".json")).write_text(json.dumps(accepted), encoding="utf-8")
    fake = tmp_path / "fake-remove.py"
    fake.write_text(FAKE, encoding="utf-8")
    base = {"repo": str(repo), "branch": "work", "remote": "origin", "stageRunner": "direct",
            "removeCommand": str(fake)}
    (queue / "close.json").write_text(json.dumps({**base, **settings}), encoding="utf-8")
    return remote, queue


def tick(queue):
    return subprocess.run(
        ["pwsh", "-NoProfile", "-File", str(ROOT / "bin" / "close-tick.ps1"), "-QueueDir", str(queue)],
        capture_output=True, text=True, timeout=180,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )


def pushed(remote):
    return git("ls-tree", "-r", "--name-only", "work", cwd=remote).stdout.splitlines()


def events(queue):
    log = queue / "closing" / "events.log"
    return log.read_text(encoding="utf-8") if log.exists() else ""


def test_page_change_without_review_is_held(tmp_path):
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["page.html"]}], {"browserGate": True})
    result = tick(queue)
    assert "page.html" not in pushed(remote), result.stdout + result.stderr
    assert "held piece p1: browser review:" in events(queue)
    assert not (tmp_path / "calls.jsonl").exists()


def test_backend_change_passes_the_gate(tmp_path):
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["tool.py"]}], {"browserGate": True})
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "tool.py" in pushed(remote)


def test_gate_is_off_without_the_setting(tmp_path):
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["page.html"]}], {})
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "page.html" in pushed(remote)


def test_closed_piece_with_a_machine_is_removed_once(tmp_path):
    ran = {"history": [{"slot": "local-1", "machine": "box-x", "rc": 0}]}
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["a.py"], **ran},
                                     {"id": "p2", "files": ["b.py"], "history": []}], {})
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr
    calls = [json.loads(x) for x in (tmp_path / "calls.jsonl").read_text(encoding="utf-8").splitlines()]
    assert len(calls) == 1
    repo = str(tmp_path / "repo")
    assert calls[0] == ["-Remove", "-Dir", repo, "-Files", "a.py", "-BriefFile", "brief.md",
                        "-Machine", "box-x"]
    assert "cleanup failed" not in events(queue)


def test_machine_falls_back_to_the_slot_name(tmp_path):
    ran = {"history": [{"slot": "box-b-4", "rc": 0}]}
    _, queue = build(tmp_path, [{"id": "p1", "files": ["a.py"], **ran}], {})
    tick(queue)
    call = json.loads((tmp_path / "calls.jsonl").read_text(encoding="utf-8").splitlines()[0])
    assert call[-2:] == ["-Machine", "box-b"]


def test_failed_cleanup_does_not_fail_the_tick(tmp_path):
    ran = {"history": [{"slot": "s-1", "machine": "box-x", "rc": 0}]}
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["a.py"], **ran}], {})
    (tmp_path / "code.txt").write_text("4", encoding="utf-8")
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "a.py" in pushed(remote)
    closed = (queue / "closing" / "closed.jsonl").read_text(encoding="utf-8")
    assert '"p1"' in closed
    assert "cleanup failed for p1" in events(queue)


def test_held_piece_is_not_removed(tmp_path):
    ran = {"history": [{"slot": "s-1", "machine": "box-x", "rc": 0}]}
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["a.py"], "check": "exit 1", **ran}], {})
    tick(queue)
    assert "a.py" not in pushed(remote)
    assert not (tmp_path / "calls.jsonl").exists()


def test_ticket_closes_when_the_remote_is_already_ahead_of_its_commit(tmp_path):
    remote, queue = build(tmp_path, [{"id": "p1", "files": ["a.py"]}], {"remote": "nowhere"})
    repo = tmp_path / "repo"
    tick(queue)
    stuck = list((queue / "closing" / "stuck").glob("*.json"))
    assert len(stuck) == 1, events(queue)
    assert json.loads(stuck[0].read_text(encoding="utf-8"))["sha"]
    # Someone else pushes the ticket's commit and one more on top of it.
    (repo / "later.txt").write_text("later\n", encoding="utf-8")
    git("add", "later.txt", cwd=repo)
    git("commit", "-m", "later", cwd=repo)
    git("push", "origin", "work", cwd=repo)
    ticket = json.loads(stuck[0].read_text(encoding="utf-8"))
    ticket["remote"] = "origin"
    (queue / "closing" / "open" / stuck[0].name).write_text(json.dumps(ticket), encoding="utf-8")
    stuck[0].unlink()
    settings = json.loads((queue / "close.json").read_text(encoding="utf-8"))
    settings["remote"] = "origin"
    (queue / "close.json").write_text(json.dumps(settings), encoding="utf-8")
    result = tick(queue)
    assert result.returncode == 0, result.stdout + result.stderr + events(queue)
    assert '"p1"' in (queue / "closing" / "closed.jsonl").read_text(encoding="utf-8")
    assert {"a.py", "later.txt"} <= set(pushed(remote))
