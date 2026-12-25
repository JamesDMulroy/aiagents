#!/usr/bin/env python3
"""orch node agent - lets the orch gateway run commands on this machine.

It dials OUT to the gateway (long poll over https), so nothing listens on this machine. Standard library only.
Start it hidden (pythonw on Windows) with the word `keepalive` on its command line so the reapers spare it:
    pythonw node_agent.py keepalive [config.json]
Config (default %LOCALAPPDATA%\\AIAgents\\orch-node.json or ~/.config/orch-node.json): {"url": "https://host", "token": "…"}
Every child process is started without a window and is stopped only by its own recorded PID.
"""
import base64, json, os, platform, socket, subprocess, sys, tempfile, threading, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path

WIN = os.name == "nt"
args = [a for a in sys.argv[1:] if a not in ("keepalive", "reap-protect")]
default_cfg = Path(os.environ["LOCALAPPDATA"]) / "AIAgents" / "orch-node.json" if WIN else Path.home() / ".config" / "orch-node.json"
cfg = json.loads(Path(args[0] if args else default_cfg).read_text(encoding="utf-8-sig"))
BASE = f"{cfg['url'].rstrip('/')}/node/{cfg['token']}"
UA = "Mozilla/5.0 (orch-node) AppleWebKit/537.36 Chrome/130 Safari/537.36"   # Cloudflare refuses python's default
NOWIN = subprocess.CREATE_NO_WINDOW if WIN else 0
LOG = Path(cfg.get("log") or (Path(tempfile.gettempdir()) / "orch-node.log"))


def log(msg):
    try:
        if LOG.exists() and LOG.stat().st_size > 2_000_000:
            LOG.unlink()
        with LOG.open("a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {msg}\n")
    except OSError:
        pass


def http(path, data=None, timeout=40):
    req = urllib.request.Request(BASE + path, data=data, method="POST" if data is not None else "GET",
                                 headers={"User-Agent": UA, "Content-Type": "application/octet-stream"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.status, r.read()


def post(path, data=b""):
    """POST with retries; returns the decoded JSON reply ({} when it could not be delivered)."""
    for attempt in range(6):
        try:
            return json.loads(http(path, data, 30)[1] or b"{}")
        except Exception as e:
            log(f"post {path.split('/')[1]} failed ({e}); retry {attempt + 1}")
            time.sleep(2 + attempt * 2)
    return {}


def command_line(job):
    cmd, shell = job["command"], (job.get("shell") or "").lower()
    if not WIN:
        return ["bash", "-lc", cmd]
    if shell == "cmd":
        return ["cmd.exe", "/d", "/c", cmd]
    if shell == "bash":
        return [cfg.get("bash", r"C:\Program Files\Git\bin\bash.exe"), "-lc", cmd]
    exe = "powershell.exe" if shell in ("powershell", "ps5") else cfg.get("pwsh", "pwsh.exe")
    # the UTF-8 line keeps non-ASCII output intact; -EncodedCommand avoids every quoting problem
    script = "[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false); $ProgressPreference='SilentlyContinue'; " + cmd
    return [exe, "-NoProfile", "-NonInteractive", "-EncodedCommand", base64.b64encode(script.encode("utf-16-le")).decode()]


def stop_tree(proc):
    if proc.poll() is not None:
        return
    if WIN:   # exact PID of the child this agent started, plus its own children
        subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], capture_output=True, creationflags=NOWIN)
    else:
        try:
            os.killpg(proc.pid, 9)
        except ProcessLookupError:
            pass


def run_exec(job):
    jid = job["id"]
    try:
        proc = subprocess.Popen(command_line(job), cwd=job.get("cwd") or None, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, creationflags=NOWIN,
                                start_new_session=not WIN)
    except Exception as e:
        post(f"/out/{jid}", f"orch-node: could not start: {e}\n".encode())
        return 127
    buf, lock = bytearray(), threading.Lock()

    def pump():
        for chunk in iter(lambda: proc.stdout.read1(65536), b""):
            with lock:
                buf.extend(chunk)

    reader = threading.Thread(target=pump, daemon=True)
    reader.start()
    deadline, note = time.time() + int(job.get("timeout_s", 600)), b""
    while True:
        ended = proc.poll() is not None
        if ended:
            reader.join(5)
        with lock:
            data, buf[:] = bytes(buf), b""
        reply = post(f"/out/{jid}", data + note) if (data or note or not ended) else {}
        note = b""
        if ended:
            return proc.returncode
        if reply.get("kill"):
            stop_tree(proc)
        elif time.time() > deadline:
            stop_tree(proc)
            note, deadline = b"\norch-node: timed out, killed\n", float("inf")
        time.sleep(1.0)


def ensure_browser():
    """Start this node's hidden headless browser when none listens on the DevTools port (setting browser_autostart)."""
    if not cfg.get("browser_autostart", True):
        return None
    try:
        import browser
        base = os.environ.get("LOCALAPPDATA") or os.path.expanduser("~/.local/share")
        res = browser.ensure(int(cfg.get("cdp_port", 9222)),
                             str(cfg.get("browser_profile") or os.path.join(base, "AIAgents", "orch-browser")))
        if res.get("started") or not res.get("up"):
            log(f"browser: {res}")
        return res
    except Exception as e:
        log(f"browser: {type(e).__name__}: {e}")
        return None


def run_job(job):
    jid, code = job["id"], 0
    log(f"job {jid} {job['kind']} {str(job.get('command', job.get('path')))[:200]!r}")
    try:
        if job["kind"] == "exec":
            code = run_exec(job)
        elif job["kind"] == "read":
            with open(job["path"], "rb") as f:
                f.seek(int(job.get("offset", 0)))
                post(f"/out/{jid}", f.read(int(job.get("max_bytes", 60000))))
        elif job["kind"] == "write":
            p = Path(job["path"])
            p.parent.mkdir(parents=True, exist_ok=True)
            with open(p, "ab" if job.get("append") else "wb") as f:
                f.write(base64.b64decode(job["content_b64"]))
        elif job["kind"] == "fill":      # a saved login into a browser tab; the values are never logged or echoed
            import cdp_fill
            ensure_browser()
            res = cdp_fill.fill(int(cfg.get("cdp_port", 9222)), job.get("hosts") or [], job.get("fields") or {},
                                str(job.get("tab") or ""), bool(job.get("submit", True)))
            post(f"/out/{jid}", json.dumps(res).encode())
            code = 1 if "error" in res else 0
        elif job["kind"] == "paste":     # a saved value into a text box of a desktop app; never logged or echoed
            import winpaste
            res = winpaste.paste(str(job.get("window") or ""), str(job.get("text") or ""),
                                 str(job.get("field") or ""), int(job.get("control", -1)))
            post(f"/out/{jid}", json.dumps(res).encode())
            code = 1 if "error" in res else 0
        else:
            raise ValueError(f"unknown job kind {job['kind']}")
    except Exception as e:
        post(f"/out/{jid}", f"orch-node: {type(e).__name__}: {e}\n".encode())
        code = 1
    post(f"/done/{jid}?code={code}")
    log(f"job {jid} ended {code}")


def main():
    q = urllib.parse.urlencode({"os": platform.system().lower(), "host": socket.gethostname(),
                                "shell": "pwsh" if WIN else "bash"})
    log(f"start pid {os.getpid()} -> {cfg['url']}")
    threading.Thread(target=ensure_browser, daemon=True).start()
    fails = 0
    while True:
        try:
            status, body = http(f"/poll?{q}", timeout=45)
            fails = 0
            if status == 200 and body:
                threading.Thread(target=run_job, args=(json.loads(body),), daemon=True).start()
        except Exception as e:
            fails += 1
            if fails in (1, 10) or fails % 100 == 0:
                log(f"poll failed x{fails}: {e}")
            time.sleep(min(30, 2 * fails))


if __name__ == "__main__":
    main()
