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
        ["git", *map(str, args)],
        cwd=cwd,
        check=True,
        capture_output=True,
        text=True,
    )


def setup_case(tmp_path, files=("a.txt",)):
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

    settings = tmp_path / "close.json"
    settings.write_text(json.dumps({"gitConfig": []}), encoding="utf-8")
    ticket = tmp_path / "t1.json"
    ticket.write_text(
        json.dumps(
            {
                "n": "t1",
                "repo": str(repo),
                "remote": str(remote),
                "branch": "work",
                "settings": str(settings),
                "files": list(files),
                "message": "close t1",
                "sha": "",
            }
        ),
        encoding="utf-8",
    )
    return remote, repo, ticket


def run_stage(step, ticket):
    return subprocess.run(
        [
            "pwsh",
            "-NoProfile",
            "-File",
            str(ROOT / "bin" / "close-tick.ps1"),
            "-Step",
            step,
            "-Ticket",
            str(ticket),
        ],
        capture_output=True,
        text=True,
        timeout=120,
    )


def push_one(tmp_path):
    remote, repo, ticket = setup_case(tmp_path)
    (repo / "a.txt").write_text("a\n", encoding="utf-8")
    result = run_stage("push", ticket)
    assert result.returncode == 0
    assert result.stdout.strip().startswith("PUSHED ")
    sha = json.loads(ticket.read_text(encoding="utf-8"))["sha"]
    assert len(sha) == 40 and all(c in "0123456789abcdef" for c in sha)
    assert git("ls-remote", remote, "refs/heads/work", cwd=repo).stdout.split()[0] == sha
    assert (repo / ".closing" / "t1.push.txt").read_text(encoding="utf-8").strip() == f"PUSHED {sha}"
    return remote, repo, ticket, sha


def test_push_commits_ticket_file_and_writes_receipt(tmp_path):
    push_one(tmp_path)


def test_push_commits_only_ticket_files(tmp_path):
    remote, repo, ticket = setup_case(tmp_path)
    (repo / "a.txt").write_text("a\n", encoding="utf-8")
    (repo / "other.txt").write_text("other\n", encoding="utf-8")
    result = run_stage("push", ticket)
    assert result.returncode == 0
    status = git("status", "--short", cwd=repo).stdout
    assert "other.txt" in status
    assert "a.txt" not in status


def test_push_rejects_wrong_branch(tmp_path):
    remote, repo, ticket = setup_case(tmp_path)
    git("checkout", "-b", "other", cwd=repo)
    (repo / "a.txt").write_text("a\n", encoding="utf-8")
    result = run_stage("push", ticket)
    assert result.returncode == 1
    assert result.stdout.startswith("FAILED")
    assert git("ls-remote", remote, "refs/heads/work", cwd=repo).stdout.split()[0] == git("rev-parse", "HEAD", cwd=repo).stdout.strip()


def test_check_push_requires_receipt(tmp_path):
    remote, repo, ticket, sha = push_one(tmp_path)
    result = run_stage("check-push", ticket)
    assert result.returncode == 0
    assert result.stdout.strip() == "ok"
    (repo / ".closing" / "t1.push.txt").unlink()
    assert run_stage("check-push", ticket).returncode == 1


def test_verify_and_check_verify(tmp_path):
    remote, repo, ticket, sha = push_one(tmp_path)
    result = run_stage("verify", ticket)
    assert result.returncode == 0
    assert f"VERIFIED {sha}" in result.stdout
    assert (repo / ".closing" / "t1.verify.txt").read_text(encoding="utf-8").strip() == f"VERIFIED {sha}"
    assert run_stage("check-verify", ticket).returncode == 0


def test_verify_lists_other_remote_branches_without_failing(tmp_path):
    remote, repo, ticket, _ = push_one(tmp_path)
    sha = subprocess.run(
        ["git", "rev-parse", "HEAD"],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
        stdin=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    ).stdout.strip()
    subprocess.run(
        ["git", "push", str(remote), f"{sha}:refs/heads/leftover"],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
        stdin=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    queue_open = tmp_path / "q" / "closing" / "open"
    queue_open.mkdir(parents=True)
    ticket = ticket.rename(queue_open / "t1.json")
    result = run_stage("verify", ticket)
    assert result.returncode == 0
    assert "remote holds 1 other branches" in result.stdout
    assert (repo / ".closing" / "t1.verify.txt").read_text(encoding="utf-8").strip().startswith("VERIFIED ")
    listed = [p for p in tmp_path.rglob("extra-branches.txt")]
    assert len(listed) == 1 and listed[0].read_text(encoding="utf-8-sig").split() == ["leftover"]


def test_verify_passes_with_one_branch_and_tags(tmp_path):
    remote, repo, ticket, sha = push_one(tmp_path)
    subprocess.run(
        ["git", "tag", "v-test"],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
        stdin=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    subprocess.run(
        ["git", "push", str(remote), "v-test"],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
        stdin=subprocess.DEVNULL,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    result = run_stage("verify", ticket)
    assert result.returncode == 0
    assert "VERIFIED" in result.stdout


def test_verify_rejects_ticket_file_missing_from_commit(tmp_path):
    remote, repo, ticket, sha = push_one(tmp_path)
    data = json.loads(ticket.read_text(encoding="utf-8"))
    data["files"].append("b.txt")
    ticket.write_text(json.dumps(data), encoding="utf-8")
    result = run_stage("verify", ticket)
    assert result.returncode == 1
    assert result.stdout.startswith("FAILED")
    assert not (repo / ".closing" / "t1.verify.txt").exists()


def test_check_verify_requires_receipt(tmp_path):
    remote, repo, ticket, sha = push_one(tmp_path)
    assert run_stage("check-verify", ticket).returncode == 1


@pytest.mark.parametrize("step", ["push", "check-push", "verify", "check-verify"])
def test_any_stage_requires_ticket(step, tmp_path):
    result = run_stage(step, tmp_path / "missing.json")
    assert result.returncode == 1
    assert result.stdout.strip() == "FAILED no ticket"


def test_a_stage_brief_waits_for_the_command_and_never_reuses_a_request():
    source = (ROOT / "bin" / "close-tick.ps1").read_text(encoding="utf-8")
    assert "pass the same request file to the runner one more time" not in source
    assert ".retry.request.json" in source and ".retry.evidence" in source
    assert "evidence_directory = $evidence2" in source
    assert "wait of at least $StageWaitSeconds seconds" in source
    assert "Never pass the same request file twice." in source
    assert "$s.stageWaitSeconds" in source


def test_a_failed_stage_is_not_continued_in_the_same_session():
    source = (ROOT / "bin" / "close-tick.ps1").read_text(encoding="utf-8")
    dispatch = source[source.index("'-BriefFile', $bf"):][:200]
    assert "'-NoAutoRetry'" in dispatch


def test_push_makes_no_second_commit_when_another_run_committed_while_it_waited(tmp_path):
    remote, repo, ticket = setup_case(tmp_path)
    (repo / "a.txt").write_text("a\n", encoding="utf-8")
    lock_script = str(ROOT / "bin" / "repo-commit-lock.ps1").replace("'", "''")
    holder = subprocess.Popen(
        ["pwsh", "-NoProfile", "-NonInteractive", "-Command",
         f". '{lock_script}'; $l = Enter-RepoCommitLock -Repo '{repo}' -WaitSeconds 30; 'held'; $null = [Console]::In.ReadLine(); Exit-RepoLock $l"],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    try:
        assert holder.stdout.readline().strip() == "held"
        waiting = subprocess.Popen(
            ["pwsh", "-NoProfile", "-File", str(ROOT / "bin" / "close-tick.ps1"), "-Step", "push", "-Ticket", str(ticket)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        __import__("time").sleep(6)
        assert waiting.poll() is None
        git("add", "a.txt", cwd=repo)
        git("commit", "-m", "close t1", cwd=repo)
        sha = git("rev-parse", "HEAD", cwd=repo).stdout.strip()
        data = json.loads(ticket.read_text(encoding="utf-8"))
        data["sha"] = sha
        ticket.write_text(json.dumps(data), encoding="utf-8")
    finally:
        holder.stdin.write("\n")
        holder.stdin.close()
        holder.wait(timeout=30)
    out, _ = waiting.communicate(timeout=120)
    assert waiting.returncode == 0 and out.strip() == f"PUSHED {sha}"
    assert git("rev-list", "--count", "HEAD", cwd=repo).stdout.strip() == "2"
    assert git("ls-remote", remote, "refs/heads/work", cwd=repo).stdout.split()[0] == sha
