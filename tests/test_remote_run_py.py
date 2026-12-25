"""remote-run.py: the Linux counterpart of remote-run.ps1, run on a worker machine by remote-gate.ps1."""
import json
import os
import subprocess
import sys
from pathlib import Path

RUNNER = Path(__file__).resolve().parents[1] / "bin" / "remote-run.py"

FAKE_GATE = r'''
import datetime, json, os, sys
a = sys.argv[1:]
opt = {a[i]: a[i + 1] for i in range(0, len(a), 2)}
with open(os.path.join(opt["--dir"], "made.txt"), "w", encoding="utf-8") as f:
    f.write("made by the worker\n")
opt["env:SF_DEMO"] = os.environ.get("SF_DEMO", "")
opt["env:safe"] = os.environ.get("GIT_CONFIG_KEY_0", "")
with open(os.path.join(opt["--dir"], "args.json"), "w", encoding="utf-8") as f:
    json.dump(opt, f)
row = {"at": datetime.datetime.now(datetime.timezone.utc).isoformat(), "to": opt["--to"], "dir": opt["--dir"], "result": "pass"}
with open(os.environ["SF_PIECE_LEDGER"], "a", encoding="utf-8") as f:
    f.write(json.dumps(row) + "\n")
print("fake gate ran")
sys.exit(int(os.environ.get("FAKE_GATE_RC", "0")))
'''


def git(*args, cwd=None):
    done = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    assert done.returncode == 0, done.stderr
    return done.stdout.strip()


def make_job(tmp_path, with_bundle=True, **extra):
    src = tmp_path / "src"
    src.mkdir()
    git("init", "-q", cwd=src)
    (src / "sub").mkdir()
    (src / "sub" / "a.txt").write_text("one\n", encoding="utf-8")
    git("add", "-A", cwd=src)
    git("-c", "user.name=t", "-c", "user.email=t@localhost", "commit", "-q", "-m", "first", cwd=src)
    snap = git("rev-parse", "HEAD", cwd=src)
    ref = "refs/remote-gate/snap/k1"
    git("update-ref", ref, snap, cwd=src)
    job = tmp_path / "root" / "in" / "k1"
    job.mkdir(parents=True)
    if with_bundle:
        git("bundle", "create", str(job / "snap.bundle"), ref, cwd=src)
    gate = tmp_path / "fake_gate.py"
    gate.write_text(FAKE_GATE, encoding="utf-8")
    (job / "brief.md").write_text("do the thing\n", encoding="utf-8")
    data = {
        "key": "k1", "repo": "demo", "snapRef": ref, "snap": snap, "rel": "sub", "files": ["a.txt", "made.txt"],
        "to": "cj", "model": "m1", "effort": "low", "check": "echo @WT@", "doc": False, "session": "",
        "gate": str(gate), "root": str(tmp_path / "root"), "minutes": 7, "shell": sys.executable,
        "keepHours": 48, "minFreeGB": 0,
    }
    data.update(extra)
    (job / "job.json").write_text(json.dumps(data), encoding="utf-8")
    return job, snap


def run(job, tmp_path, **env):
    full = dict(os.environ, SF_PIECE_LEDGER=str(tmp_path / "pieces.jsonl"), **env)
    return subprocess.run([sys.executable, str(RUNNER), str(job)], capture_output=True, text=True, env=full)


def result(job):
    return json.loads((job / "out" / "result.json").read_text(encoding="utf-8"))


def test_runs_the_gate_in_a_working_tree_and_returns_the_patch(tmp_path):
    job, snap = make_job(tmp_path)
    done = run(job, tmp_path)
    assert done.returncode == 0, done.stderr
    assert result(job) == {"rc": 0, "note": "ran", "base": snap}
    wt = tmp_path / "root" / "wt" / "k1"
    opt = json.loads((wt / "sub" / "args.json").read_text(encoding="utf-8"))
    assert Path(opt["--dir"]) == wt / "sub"
    assert opt["--to"] == "cj" and opt["--model"] == "m1" and opt["--minutes"] == "7"
    assert opt["--files"] == "a.txt,made.txt"
    assert Path(opt["--brief-file"]) == job / "brief.md"
    assert opt["--check"] == "echo " + str(wt)
    patch = (job / "out" / "out.patch").read_text(encoding="utf-8")
    assert "sub/made.txt" in patch and "made by the worker" in patch
    assert "fake gate ran" in (job / "out" / "gate.out").read_text(encoding="utf-8")
    ledger = json.loads((job / "out" / "ledger.json").read_text(encoding="utf-8"))
    assert Path(ledger["dir"]) == wt / "sub"
    assert (tmp_path / "root" / "wt" / "k1.base").read_text(encoding="utf-8").strip() == snap


def test_the_gate_exit_code_goes_into_the_result(tmp_path):
    job, snap = make_job(tmp_path)
    done = run(job, tmp_path, FAKE_GATE_RC="3")
    assert done.returncode == 0
    assert result(job)["rc"] == 3 and result(job)["note"] == "ran"


def test_a_piece_without_a_check_gets_the_always_true_check(tmp_path):
    job, _ = make_job(tmp_path, check="", doc=True)
    assert run(job, tmp_path).returncode == 0
    opt = json.loads((tmp_path / "root" / "wt" / "k1" / "sub" / "args.json").read_text(encoding="utf-8"))
    assert opt["--check"] == "true"


def test_a_missing_snapshot_asks_for_a_full_bundle(tmp_path):
    job, _ = make_job(tmp_path, with_bundle=False)
    done = run(job, tmp_path)
    assert done.returncode == 0
    assert result(job) == {"rc": 5, "note": "need-full", "base": ""}


def test_a_broken_job_file_is_a_runner_error(tmp_path):
    job, _ = make_job(tmp_path)
    (job / "job.json").write_text("{", encoding="utf-8")
    done = run(job, tmp_path)
    assert done.returncode == 1
    assert result(job)["rc"] == 4 and result(job)["note"].startswith("runner error: ")


def test_machine_settings_reach_the_gate_as_environment_variables(tmp_path):
    job, _ = make_job(tmp_path, env={"SF_DEMO": "from the machine entry"})
    assert run(job, tmp_path).returncode == 0
    seen = json.loads((tmp_path / "root" / "wt" / "k1" / "sub" / "args.json").read_text(encoding="utf-8"))
    assert seen["env:SF_DEMO"] == "from the machine entry"
    assert seen["env:safe"] == ""


def test_a_named_owner_lets_this_account_read_the_working_tree(tmp_path):
    # The account does not exist here: the hand-over is skipped, the piece still runs.
    job, _ = make_job(tmp_path, user="no-such-account-here")
    assert run(job, tmp_path).returncode == 0
    assert result(job)["rc"] == 0
    seen = json.loads((tmp_path / "root" / "wt" / "k1" / "sub" / "args.json").read_text(encoding="utf-8"))
    assert seen["env:safe"] == "safe.directory"
    assert "made.txt" in (job / "out" / "out.patch").read_text(encoding="utf-8")


def test_low_disk_reports_old_job_folders_without_deleting(tmp_path):
    job, _ = make_job(tmp_path, minFreeGB=1e9, runSeconds=600, checkMinutes=5)
    root = tmp_path / "root"
    now = __import__("time").time()
    for name, hours in (("old", 3), ("new", 0.5)):
        for folder in (root / "wt" / name, root / "in" / name):
            folder.mkdir(parents=True)
            os.utime(str(folder), (now - hours * 3600, now - hours * 3600))
    done = run(job, tmp_path)
    assert done.returncode == 0, done.stderr
    assert result(job)["rc"] == 4 and "disk is low" in result(job)["note"]
    assert (root / "wt" / "old").is_dir() and (root / "in" / "old").is_dir()
    report = (job / "out" / "retention.txt").read_text(encoding="utf-8")
    assert str(root / "wt" / "old") in report and str(root / "in" / "old") in report
    assert str(root / "wt" / "new") not in report
    assert (root / "wt" / "new").exists() and (root / "in" / "new").exists()
