#!/usr/bin/env python3
"""Test of the node register and the job scope, on a spare port with throwaway settings:
a node added to nodes.json is accepted without a restart, a removed one is refused, and a local job runs in
its own systemd scope (not in the gateway's cgroup). Run it as root with the gateway's own Python:

    <gateway folder>/venv/bin/python test_nodes_register.py        (exit code 0 = every check passed)
"""
import json, os, secrets, socket, subprocess, sys, tempfile, time, urllib.error, urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f"   [{detail}]" if detail and not ok else ""))
    if not ok:
        fails.append(name)


def status(url):
    req = urllib.request.Request(url, headers={"User-Agent": "test"})
    try:
        with urllib.request.urlopen(req, timeout=40) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code


def main():
    tmp = Path(tempfile.mkdtemp(prefix="orch-nodes-test-"))
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    base = f"http://127.0.0.1:{port}"
    tok = secrets.token_hex(16)
    cfg = {"accounts": {secrets.token_hex(16): "acct-a"}, "nodes": {}, "listen_port": port,
           "state_dir": str(tmp / "state"), "audit_log": str(tmp / "audit.jsonl"),
           "nodes_file": str(tmp / "nodes.json"),
           "job_scope": {"slice": "orch-test-jobs.slice", "memory_max": "256M", "oom_score_adj": 600}}
    (tmp / "config.json").write_text(json.dumps(cfg))
    env = {**os.environ, "ORCH_CONFIG": str(tmp / "config.json")}
    proc = subprocess.Popen([sys.executable, str(HERE / "gateway.py")], env=env)
    try:
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", port), 0.2).close()
                break
            except OSError:
                time.sleep(0.2)
        check("unknown node refused", status(f"{base}/node/{tok}/poll") == 404)
        (tmp / "nodes.json").write_text(json.dumps({tok: "newbox"}))
        check("node added to register accepted without restart", status(f"{base}/node/{tok}/poll") in (200, 204))
        time.sleep(1.1)                      # a new mtime
        (tmp / "nodes.json").write_text(json.dumps({}))
        check("node removed from register refused", status(f"{base}/node/{tok}/poll") == 404)
        (tmp / "nodes.json").write_text("{half")
        check("broken register keeps the gateway up", status(f"{base}/node/{tok}/poll") == 404 and proc.poll() is None)
    finally:
        proc.terminate()
        proc.wait(10)

    sys.path.insert(0, str(HERE))
    os.environ["ORCH_CONFIG"] = str(tmp / "config.json")
    import gateway
    out = subprocess.run(gateway.local_argv("cat /proc/self/cgroup; cat /proc/self/oom_score_adj"),
                         capture_output=True, text=True, timeout=60).stdout
    check("job runs in its own scope", "orch-test-jobs.slice" in out, out.strip())
    check("job is killed before the gateway on OOM", out.strip().endswith("600"), out.strip())
    print("PASS" if not fails else f"FAILED: {fails}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
