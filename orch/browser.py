"""Start and probe a hidden local Chromium-family browser."""

import os
import shutil
import subprocess
import time
from urllib.request import urlopen


def find() -> str:
    if os.name == "nt":
        roots = [os.environ.get("ProgramFiles(x86)"), os.environ.get("ProgramFiles"),
                 os.environ.get("LOCALAPPDATA")]
        candidates = [
            os.path.join(roots[0] or "", "Microsoft", "Edge", "Application", "msedge.exe"),
            os.path.join(roots[1] or "", "Microsoft", "Edge", "Application", "msedge.exe"),
            os.path.join(roots[1] or "", "Google", "Chrome", "Application", "chrome.exe"),
            os.path.join(roots[2] or "", "Google", "Chrome", "Application", "chrome.exe"),
        ]
        return next((path for path in candidates if os.path.isfile(path)), "")
    for name in ("microsoft-edge", "google-chrome", "chromium", "chromium-browser"):
        path = shutil.which(name)
        if path:
            return path
    return ""


def command(exe: str, port: int, profile: str) -> list:
    return [exe, "--headless=new", f"--remote-debugging-port={port}",
            "--remote-debugging-address=127.0.0.1", f"--user-data-dir={profile}",
            "--no-first-run", "--no-default-browser-check", "--disable-gpu",
            "about:blank"]


def is_up(port: int) -> bool:
    try:
        with urlopen(f"http://127.0.0.1:{port}/json/version", timeout=2) as response:
            return response.status == 200
    except Exception:
        return False


def start(cmd: list):
    options = {"stdin": subprocess.DEVNULL, "stdout": subprocess.DEVNULL,
               "stderr": subprocess.DEVNULL, "close_fds": True}
    if os.name == "nt":
        options["creationflags"] = subprocess.CREATE_NO_WINDOW
    return subprocess.Popen(cmd, **options)


def ensure(port, profile, exe="", probe=is_up, launch=start, find=find,
           wait=15.0, pause=0.25) -> dict:
    if probe(port):
        return {"up": True, "started": False}
    exe = exe or find()
    if not exe:
        return {"up": False, "started": False, "error": "no browser found on this node"}
    os.makedirs(profile, exist_ok=True)
    proc = launch(command(exe, port, profile))
    deadline = time.monotonic() + wait
    while True:
        if probe(port):
            return {"up": True, "started": True, "pid": proc.pid}
        if time.monotonic() >= deadline:
            return {"up": False, "started": True, "pid": proc.pid,
                    "error": "browser did not open its DevTools port in time"}
        if pause:
            time.sleep(pause)
