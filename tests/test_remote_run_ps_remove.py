import json
import os
import subprocess
import time
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
RUNNER = ROOT / "bin" / "remote-run.ps1"


def run_hidden(args, **kwargs):
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
    return subprocess.run(args, capture_output=True, text=True, creationflags=flags, **kwargs)


def make_job(tmp_path, key="k1", **fields):
    root = tmp_path / "root"
    (root / "mirror").mkdir(parents=True)
    (root / "wt").mkdir()
    job = tmp_path / "job"
    (job / "out").mkdir(parents=True)
    data = {"root": str(root), "repo": "repo", "key": key, **fields}
    (job / "job.json").write_text(json.dumps(data), encoding="utf-8")
    return root, job


def make_worktree(root, key):
    mirror = root / "mirror" / "repo.git"
    scratch = root.parent / f"clone-{key}"
    if not mirror.exists():
        run_hidden(["git", "init", "--bare", str(mirror)], check=True)
    run_hidden(["git", "clone", str(mirror), str(scratch)], check=True)
    run_hidden(["git", "-C", str(scratch), "config", "user.email", "test@example.com"], check=True)
    run_hidden(["git", "-C", str(scratch), "config", "user.name", "Test"], check=True)
    (scratch / "file.txt").write_text(key, encoding="utf-8")
    run_hidden(["git", "-C", str(scratch), "add", "file.txt"], check=True)
    run_hidden(["git", "-C", str(scratch), "commit", "-m", "initial"], check=True)
    commit = run_hidden(["git", "-C", str(scratch), "rev-parse", "HEAD"], check=True).stdout.strip()
    run_hidden(["git", "-C", str(scratch), "push", "origin", "HEAD"], check=True)
    wt = root / "wt" / key
    run_hidden(["git", "-C", str(mirror), "worktree", "add", "--detach", str(wt), commit], check=True)
    (root / "wt" / f"{key}.base").write_text(commit, encoding="utf-8")
    return mirror, wt


def run_remove(job):
    return run_hidden(["pwsh", "-NoProfile", "-NonInteractive", "-File", str(RUNNER), str(job)])


def result(job):
    return json.loads((job / "out" / "result.json").read_text(encoding="utf-8"))


def test_remove_deletes_worktree_and_base_and_does_not_run_gate(tmp_path):
    root, job = make_job(tmp_path, remove=True)
    mirror, wt = make_worktree(root, "k1")
    marker = tmp_path / "gate-ran"
    gate = tmp_path / "gate.ps1"
    gate.write_text(f"Set-Content -LiteralPath '{marker}' -Value ran", encoding="utf-8")
    data = json.loads((job / "job.json").read_text(encoding="utf-8"))
    data.update(gate=str(gate), snap="unused", snapRef="unused", shell="pwsh", files=[])
    (job / "job.json").write_text(json.dumps(data), encoding="utf-8")

    completed = run_remove(job)

    assert completed.returncode == 0, completed.stdout + completed.stderr
    assert not wt.exists()
    assert not (root / "wt" / "k1.base").exists()
    assert str(wt) not in run_hidden(["git", "-C", str(mirror), "worktree", "list"], check=True).stdout
    assert result(job)["rc"] == 0
    assert result(job)["note"] == "removed"
    assert not marker.exists()


def test_remove_missing_worktree_succeeds(tmp_path):
    root, job = make_job(tmp_path, remove=True)
    completed = run_remove(job)
    assert completed.returncode == 0, completed.stdout + completed.stderr
    assert result(job)["rc"] == 0
    assert result(job)["note"] == "removed"


def test_remove_only_removes_requested_worktree(tmp_path):
    root, job = make_job(tmp_path, remove=True)
    _, first = make_worktree(root, "k1")
    _, second = make_worktree(root, "k2")
    completed = run_remove(job)
    assert completed.returncode == 0, completed.stdout + completed.stderr
    assert not first.exists()
    assert not (root / "wt" / "k1.base").exists()
    assert second.exists()
    assert (root / "wt" / "k2.base").exists()


@pytest.mark.parametrize("key", ["", "..", "a/b", "a\\b"])
def test_remove_rejects_unsafe_key_without_removing_worktrees(tmp_path, key):
    root, job = make_job(tmp_path, key=key, remove=True)
    _, keep = make_worktree(root, "k1")
    completed = run_remove(job)
    info = result(job)
    assert info["rc"] == 4
    assert info["note"].startswith("runner error:")
    assert keep.exists()


def test_remove_needs_no_gate_fields_and_does_not_start_gate(tmp_path):
    root, job = make_job(tmp_path, remove=True)
    _, wt = make_worktree(root, "k1")
    completed = run_remove(job)
    assert completed.returncode == 0, completed.stdout + completed.stderr
    assert result(job)["note"] == "removed"
    assert not wt.exists()


def test_low_disk_reports_aged_unowned_paths_without_removing_them(tmp_path):
    root, job = make_job(tmp_path, minFreeGB=99999999)
    worktree = root / "wt" / "unregistered"
    inputs = root / "in" / "unregistered"
    old = time.time() - 72 * 3600
    for folder in worktree, inputs:
        folder.mkdir(parents=True)
        (folder / "preserve.txt").write_text("keep", encoding="utf-8")
        os.utime(folder, (old, old))

    completed = run_remove(job)

    assert completed.returncode == 0, completed.stdout + completed.stderr
    assert result(job)["rc"] == 4
    assert "disk is low" in result(job)["note"]
    for folder in worktree, inputs:
        assert (folder / "preserve.txt").read_text(encoding="utf-8") == "keep"
    report = (job / "out" / "retention.txt").read_text(encoding="utf-8")
    assert str(worktree) in report and str(inputs) in report
