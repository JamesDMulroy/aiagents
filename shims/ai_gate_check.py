"""ai_gate_check.py <codex|claude|opencode> [args...]  ->  exit 0 allow, exit 2 block.

Piece rule: when an AI (claude.exe, codex.exe or opencode.exe is an ancestor of this
process) starts a headless worker - `codex exec`, `claude -p/--print`, `opencode run` - it
must go through bin/piece.ps1, which sets PIECE_GATE=<its PID>. A worker the gate started
cannot start workers of its own. People typing these commands in a terminal are not
affected (no AI ancestor). Used by the optional PATH shims in this folder and by
bin/codex-launch.ps1. Never blocks on its own errors.

PIECE_GATE is advisory, not a security boundary: any process can set it. The shims stop
well-meaning agents from skipping the gate; they do not contain a hostile one.
"""
import ctypes
import ctypes.wintypes as wt
import os
import sys

AI = {"claude.exe", "codex.exe", "opencode.exe"}
GATE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "bin", "piece.ps1")


def headless(kind, args):
    a = [x.lower() for x in args]
    if any(x in ("--version", "--help", "-h", "-v", "login", "logout") for x in a):
        return False
    if kind == "codex":
        return "exec" in a or "e" in a[:1]
    if kind == "claude":
        return "-p" in a or "--print" in a
    if kind == "opencode":
        return "run" in a[:2]
    return False


class PE(ctypes.Structure):
    _fields_ = [("dwSize", wt.DWORD), ("cntUsage", wt.DWORD), ("th32ProcessID", wt.DWORD),
                ("th32DefaultHeapID", ctypes.c_size_t), ("th32ModuleID", wt.DWORD),
                ("cntThreads", wt.DWORD), ("th32ParentProcessID", wt.DWORD),
                ("pcPriClassBase", ctypes.c_long), ("dwFlags", wt.DWORD), ("szExeFile", ctypes.c_char * 260)]


def ai_ancestor():
    k = ctypes.windll.kernel32
    snap = k.CreateToolhelp32Snapshot(2, 0)
    if snap in (0, -1, 0xFFFFFFFF, 0xFFFFFFFFFFFFFFFF):
        return None
    procs = {}
    try:
        e = PE()
        e.dwSize = ctypes.sizeof(PE)
        ok = k.Process32First(snap, ctypes.byref(e))
        while ok:
            procs[e.th32ProcessID] = (e.th32ParentProcessID, e.szExeFile.decode("mbcs", "ignore").lower())
            ok = k.Process32Next(snap, ctypes.byref(e))
    finally:
        k.CloseHandle(snap)
    # Walk up from here. Reaching the gate (PIECE_GATE = piece.ps1's PID) before any AI
    # means the gate launched this; meeting an AI first means an AI (or a gated worker)
    # is starting a worker of its own.
    try:
        gate = int(os.environ.get("PIECE_GATE", "0"))
    except ValueError:
        gate = 0
    pid, seen = os.getpid(), set()
    for _ in range(40):
        if pid not in procs or pid in seen:
            return None
        seen.add(pid)
        ppid, _name = procs[pid]
        if gate and ppid == gate:
            return None
        if ppid in procs and procs[ppid][1] in AI:
            return procs[ppid][1]
        pid = ppid
    return None


def main():
    if len(sys.argv) < 2:
        return 0
    kind, args = sys.argv[1].lower(), sys.argv[2:]
    if not headless(kind, args):
        return 0
    who = ai_ancestor()
    if not who:
        return 0
    sys.stderr.write(
        f"piece-gate: BLOCKED headless `{kind}` started by an AI ({who}). Workers get SMALL pieces only.\n"
        f"Use: pwsh -NoProfile -File {GATE} -To <opencode|account alias> [-Model <m>] -Dir <repo> "
        '-Files <1-3 files> -Check "<test command>" -BriefFile <brief.md>\n'
        "Guide: docs/ROUTING.md in the AIAgents toolkit\n")
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception:
        sys.exit(0)
