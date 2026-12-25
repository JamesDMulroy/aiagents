"""Linux stand-in for kicad_mcp/utils/winproc.py (owned child processes, exact identities, a named lock).

Same surface: identity(pid), Mutex(name), Tree().spawn()/close(), assert_hidden(). A tree is one process
session: every child starts as a session leader and close() kills the whole session, descendants included.
"""
import fcntl, hashlib, os, signal, subprocess, tempfile, threading, time
from pathlib import Path


def assert_hidden():
    return None                                             # a server has no screen


def _stat(pid):
    try:
        return Path(f"/proc/{int(pid)}/stat").read_text().rsplit(")", 1)[1].split()
    except (OSError, ValueError, IndexError):
        return None


def identity(pid):
    """{'pid', 'created'} for a live process, None once it is gone (a zombie counts as gone)."""
    fields = _stat(pid)
    if not fields or fields[0] in ("Z", "X"):
        return None
    return {"pid": int(pid), "created": int(fields[19])}    # start time in clock ticks since boot


class Mutex:
    def __init__(self, name):
        folder = Path(tempfile.gettempdir()) / f"kicad-mcp-locks-{os.getuid()}"
        folder.mkdir(mode=0o700, exist_ok=True)
        self.handle = open(folder / hashlib.sha256(str(name).encode()).hexdigest(), "a")

    def __enter__(self):
        fcntl.flock(self.handle, fcntl.LOCK_EX)
        return self

    def __exit__(self, *args):
        fcntl.flock(self.handle, fcntl.LOCK_UN)
        self.handle.close()


def _session_members(sid):
    out = []
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            fields = _stat(entry)
            if fields and fields[0] not in ("Z", "X") and int(fields[3]) == sid:
                out.append(int(entry))
    return out


class Tree:
    def __init__(self):
        self._close_lock = threading.Lock()
        self.handle = []                                    # session ids of the children started here

    def spawn(self, argv, **kwargs):
        if not argv:
            raise ValueError("Use an executable directly.")
        kwargs.pop("creationflags", None)
        process = subprocess.Popen(argv, shell=False, start_new_session=True, **kwargs)
        self.handle.append(process.pid)
        return process

    def close(self):
        with self._close_lock:
            sessions, self.handle = self.handle or [], None
            for sid in sessions:
                deadline = time.monotonic() + 10
                while True:
                    members = _session_members(sid)
                    if not members or time.monotonic() > deadline:
                        break
                    for pid in members:
                        try:
                            os.kill(pid, signal.SIGKILL)
                        except OSError:
                            pass
                    time.sleep(.02)

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()
