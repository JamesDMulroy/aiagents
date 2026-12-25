"""Removal requests for the Linux remote runner."""
import json
import shutil

import pytest

from test_remote_run_py import FAKE_GATE, make_job, result, run, git


pytestmark = pytest.mark.skipif(shutil.which("git") is None, reason="git is required")


def remove_job(normal_job, **extra):
    data = json.loads((normal_job / "job.json").read_text(encoding="utf-8"))
    data.update(extra)
    data["remove"] = True
    label = str(data.get("key", "empty")).replace("/", "_").replace("\\", "_")
    job = normal_job.parent / ("remove-" + label + "-" + str(len(list(normal_job.parent.glob("remove-*")))))
    job.mkdir()
    (job / "job.json").write_text(json.dumps(data), encoding="utf-8")
    return job


def test_removes_existing_piece_without_running_gate(tmp_path):
    job, _ = make_job(tmp_path)
    assert run(job, tmp_path).returncode == 0
    root = tmp_path / "root"
    wt = root / "wt" / "k1"
    assert wt.exists() and (root / "wt" / "k1.base").exists()
    listed = git("-C", str(root / "mirror" / "demo.git"), "worktree", "list")
    assert "k1" in listed
    marker = tmp_path / "gate-started"
    gate = tmp_path / "fake_gate.py"
    gate.write_text(FAKE_GATE.replace("import datetime, json, os, sys", "import datetime, json, os, sys\nopen(" + repr(str(marker)) + ", 'a').write('x')"), encoding="utf-8")
    before = marker.read_text(encoding="utf-8").count("x") if marker.exists() else 0
    done = run(remove_job(job), tmp_path)
    assert done.returncode == 0, done.stderr
    assert not wt.exists() and not (root / "wt" / "k1.base").exists()
    assert "k1" not in git("-C", str(root / "mirror" / "demo.git"), "worktree", "list")
    assert result(job.parent / "remove-k1-0") == {"rc": 0, "note": "removed", "base": ""}
    assert (marker.read_text(encoding="utf-8").count("x") if marker.exists() else 0) == before


def test_removing_missing_piece_succeeds(tmp_path):
    job, _ = make_job(tmp_path)
    removal = remove_job(job)
    done = run(removal, tmp_path)
    assert done.returncode == 0
    assert result(removal) == {"rc": 0, "note": "removed", "base": ""}


def test_removal_keeps_other_piece(tmp_path):
    job, _ = make_job(tmp_path)
    assert run(job, tmp_path).returncode == 0
    (tmp_path / "other").mkdir()
    other, _ = make_job(tmp_path / "other")
    other_data = json.loads((other / "job.json").read_text(encoding="utf-8"))
    other_data.update(root=str(tmp_path / "root"), key="k2")
    (other / "job.json").write_text(json.dumps(other_data), encoding="utf-8")
    assert run(other, tmp_path).returncode == 0
    assert run(remove_job(job), tmp_path).returncode == 0
    assert (tmp_path / "root" / "wt" / "k2").exists()


@pytest.mark.parametrize("key", ["a/b", "a\\b", "..", ""])
def test_invalid_removal_key_is_rejected_without_removing_worktrees(tmp_path, key):
    job, _ = make_job(tmp_path)
    assert run(job, tmp_path).returncode == 0
    removal = remove_job(job, key=key)
    done = run(removal, tmp_path)
    assert done.returncode == 1
    result_dir = removal / "out" / "result.json"
    assert result_dir.exists()
    error = json.loads(result_dir.read_text(encoding="utf-8"))
    assert error["rc"] == 4 and error["note"].startswith("runner error:")
    assert (tmp_path / "root" / "wt" / "k1").exists()


def test_removal_needs_only_root_repo_and_key(tmp_path):
    job, _ = make_job(tmp_path)
    assert run(job, tmp_path).returncode == 0
    data = {k: v for k, v in json.loads((job / "job.json").read_text(encoding="utf-8")).items()
            if k in ("root", "repo", "key")}
    data["remove"] = True
    removal = job.parent / "remove-minimal"
    removal.mkdir()
    (removal / "job.json").write_text(json.dumps(data), encoding="utf-8")
    assert run(removal, tmp_path).returncode == 0
    assert result(removal) == {"rc": 0, "note": "removed", "base": ""}
