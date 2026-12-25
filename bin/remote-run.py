#!/usr/bin/env python3
# Linux worker runner for remote-gate jobs.
import json
import os
import re
import shutil
import subprocess
import sys
import time
from collections import deque
from datetime import datetime, timedelta, timezone
from pathlib import Path


def write_result(out, rc, note, base=""):
    data = {"rc": rc, "note": note, "base": base}
    (out / "result.json").write_text(json.dumps(data, separators=(",", ":")), encoding="utf-8")


def git(args, check=True):
    done = subprocess.run(["git"] + list(args), capture_output=True, text=True,
                          creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                          encoding="utf-8", errors="replace")
    if check and done.returncode:
        text = (done.stdout + done.stderr).strip()
        raise RuntimeError("git {}: {}".format(" ".join(args), text))
    return done


def remove_path(path):
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(str(path), ignore_errors=True)
    else:
        try:
            path.unlink()
        except FileNotFoundError:
            pass


def remove_piece(mirror, wt, base_file, out, key):
    if not key or key in (".", "..") or "/" in key or "\\" in key:
        raise ValueError("invalid piece key")
    if mirror.exists():
        git(["-C", str(mirror), "worktree", "remove", "--force", str(wt)], check=False)
    remove_path(wt)
    remove_path(base_file)
    if mirror.exists():
        git(["-C", str(mirror), "worktree", "prune"], check=False)
    write_result(out, 0, "removed")


def give_to(owner, *paths):
    # The worker runs as another account: it must own the working tree it edits.
    for path in paths:
        if not path.exists():
            continue
        for parent, dirs, names in os.walk(str(path)):
            for name in [""] + dirs + names:
                try:
                    shutil.chown(os.path.join(parent, name) if name else parent, user=owner)
                except (OSError, LookupError):
                    pass


def report_retention(root, job, key, keep_hours, out):
    """Record candidates for review. An age cutoff confers no ownership."""
    cutoff = time.time() - float(keep_hours) * 3600
    deadline = time.monotonic() + 5
    candidates = []
    for parent, current in ((root / "wt", root / "wt" / key), (root / "in", job)):
        try:
            if parent.is_symlink():
                continue
            with os.scandir(parent) as entries:
                for entry in entries:
                    if len(candidates) >= 40 or time.monotonic() >= deadline:
                        break
                    try:
                        path = Path(entry.path)
                        if (entry.is_dir(follow_symlinks=False) and path.resolve() != current.resolve()
                                and entry.stat(follow_symlinks=False).st_mtime < cutoff):
                            candidates.append(str(path))
                    except OSError:
                        continue
        except OSError:
            continue
    (out / "retention.txt").write_text("".join(path + "\n" for path in candidates), encoding="utf-8")


def ledger_line(ledger, workdir, started):
    wanted = workdir.resolve()
    cutoff = started - timedelta(seconds=5)
    try:
        with ledger.open("r", encoding="utf-8") as stream:
            lines = deque(stream, maxlen=40)
    except (OSError, UnicodeError):
        return None
    found = None
    for line in lines:
        try:
            item = json.loads(line)
            if not item.get("dir") or Path(str(item["dir"])).resolve() != wanted:
                continue
            stamp = item.get("at")
            if not stamp:
                continue
            if isinstance(stamp, str):
                stamp = stamp.replace("Z", "+00:00")
            at = datetime.fromisoformat(stamp)
            if at.tzinfo is None:
                at = at.replace(tzinfo=timezone.utc)
            if at >= cutoff:
                found = line.rstrip("\r\n")
        except Exception:
            continue
    return found


def main():
    job = Path(sys.argv[1])
    out = job / "out"
    out.mkdir(parents=True, exist_ok=True)
    base = ""
    try:
        data = json.loads((job / "job.json").read_text(encoding="utf-8"))
        root = Path(str(data["root"]))
        key = str(data["key"])
        keep_hours = data.get("keepHours", 48)
        min_free = float(data.get("minFreeGB", 2.0))
        seg = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]*")
        if not seg.fullmatch(key) or not all(seg.fullmatch(s) for s in str(data["repo"]).split("/")):
            raise ValueError("invalid piece key or repo name")
        mirror = root / "mirror" / (str(data["repo"]) + ".git")
        wt = root / "wt" / key
        base_file = root / "wt" / (key + ".base")
        if data.get("remove"):
            remove_piece(mirror, wt, base_file, out, key)
            return 0
        owner = str(data.get("user") or "")
        if owner:
            # This account reads a working tree that another account owns.
            # Trust only this piece's two folders, not every folder on the host.
            os.environ.update({"GIT_CONFIG_COUNT": "2",
                               "GIT_CONFIG_KEY_0": "safe.directory", "GIT_CONFIG_VALUE_0": mirror.as_posix(),
                               "GIT_CONFIG_KEY_1": "safe.directory", "GIT_CONFIG_VALUE_1": wt.as_posix()})
        gate_env = dict(os.environ)
        for name, value in (data.get("env") or {}).items():
            gate_env[str(name)] = str(value)

        os.utime(str(job), None)
        if wt.exists():
            os.utime(str(wt), None)
        if min_free > 0:
            try:
                free = shutil.disk_usage(str(root)).free / (1024 ** 3)
                if free < min_free:
                    longest = (float(data.get("runSeconds") or 3600) + float(data.get("checkMinutes") or 0) * 60 + 600) / 3600
                    try:
                        report_retention(root, job, key, min(float(keep_hours), max(1.0, longest)), out)
                    except OSError as exc:
                        print(f"retention report unavailable: {exc}", file=sys.stderr)
                    write_result(out, 4, "the machine's disk is low: {:.1f} GB free, {} needed".format(free, min_free).replace(".0 needed", " needed"))
                    return 0
            except OSError:
                pass

        try:
            report_retention(root, job, key, keep_hours, out)
        except OSError as exc:
            print(f"retention report unavailable: {exc}", file=sys.stderr)

        (root / "mirror").mkdir(parents=True, exist_ok=True)
        (root / "wt").mkdir(parents=True, exist_ok=True)
        if not mirror.exists():
            git(["init", "-q", "--bare", str(mirror)])
            (mirror / "info" / "exclude").write_text("testResults.xml\ncoverage.xml\n", encoding="utf-8")

        bundle = job / "snap.bundle"
        snap_ref = str(data["snapRef"])
        snap = str(data["snap"])
        if bundle.exists():
            fetched = git(["-C", str(mirror), "fetch", "-q", str(bundle), "+{}:{}".format(snap_ref, snap_ref)], check=False)
            if fetched.returncode:
                write_result(out, 5, "need-full")
                return 0
        checked = git(["-C", str(mirror), "cat-file", "-e", snap + "^{commit}"], check=False)
        if checked.returncode:
            write_result(out, 5, "need-full")
            return 0

        # Continue in the kept tree only when it was built on the snapshot sent now; otherwise start again.
        resume = bool(data.get("session")) and wt.exists() and base_file.exists()
        if resume and base_file.read_text(encoding="utf-8").strip() != snap:
            resume = False
        if resume:
            base = base_file.read_text(encoding="utf-8").strip()
        else:
            if wt.exists():
                git(["-C", str(mirror), "worktree", "remove", "--force", str(wt)], check=False)
                remove_path(wt)
            git(["-C", str(mirror), "worktree", "prune"])
            git(["-C", str(mirror), "-c", "core.autocrlf=false", "worktree", "add", "-q", "--detach", str(wt), snap])
            git(["-C", str(wt), "config", "core.autocrlf", "false"])
            base = snap
            base_file.write_text(base, encoding="utf-8")
            if owner:
                give_to(owner, wt, mirror / "worktrees" / key)

        workdir = wt / str(data["rel"]) if data.get("rel") else wt
        args = []
        for name, value in (("--to", data.get("to")), ("--dir", str(workdir)),
                            ("--files", ",".join(map(str, data.get("files") or []))),
                            ("--brief-file", str(job / "brief.md")), ("--model", data.get("model")),
                            ("--minutes", data.get("minutes")),
                            ("--check", str(data.get("check") or "true").replace("@WT@", str(wt)))):
            if name in ("--to", "--model", "--minutes") and value in (None, ""):
                continue
            args += [name, str(value)]
        gate = str(data["gate"])
        command = ([str(data["shell"]), gate] if data.get("shell") else [gate]) + args
        started = datetime.now(timezone.utc)
        with (out / "gate.out").open("wb") as stream:
            gate_run = subprocess.run(command, stdout=stream, stderr=subprocess.STDOUT, env=gate_env,
                                      creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        git(["-C", str(wt), "add", "-A"])
        git(["-C", str(wt), "diff", "--cached", "--binary", "--output=" + str(out / "out.patch"), base])

        ledger_name = os.environ.get("SF_PIECE_LEDGER")
        ledger = Path(ledger_name) if ledger_name else Path(os.environ.get("SF_STATE_DIR", "/var/lib/aiagents")) / "pieces.jsonl"
        line = ledger_line(ledger, workdir, started)
        if line is not None:
            (out / "ledger.json").write_text(line, encoding="utf-8")
        write_result(out, gate_run.returncode, "ran", base)
        return 0
    except Exception as exc:
        try:
            write_result(out, 4, "runner error: " + str(exc), base)
        except Exception:
            pass
        return 1


if __name__ == "__main__":
    sys.exit(main())
