"""piece_guard.py - optional PreToolUse hook for Codex or Claude Code (run with pythonw.exe:
no console window).

Workers get SMALL pieces only. Worker launches by an AI must go through bin/piece.ps1 (file
cap, check, step/token/time caps, quota preflight, ledger). This hook blocks direct
`codex exec`, `codex-<account> exec`, `claude -p` and `opencode run`, and oversized or
unscoped native subagent briefs (no "Files:" / "Done when:" line, or over 6000 chars).

Reads the hook JSON on stdin. Blocks with exit 2 + reason on stderr (and a JSON decision on
stdout); allows with exit 0. Never fails closed on its own errors.
A guard rail for cooperative agents, not a security boundary (see SECURITY.md).
"""
import json
import os
import re
import sys
import time

GATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "piece.ps1")
HOW = (
    "Delegate ONE small piece through the gate instead:\n"
    f"  pwsh -NoProfile -File {GATE} -To <opencode|account alias> [-Model <m>] -Dir <repo> "
    '-Files <1-3 files> -Check "<test command>" -BriefFile <brief.md>\n'
    "Write the test first. One function / one file per piece; continue a failing piece with -Session <id>.\n"
    "Guide: docs/ROUTING.md in the AIAgents toolkit"
)
POS = r"(?im)(^|[;&|(\n{]\s*|&\s*[\"']?)"
SHELL_RULES = [
    ("codex exec", POS + r"(codex(-[A-Za-z0-9_]+)?)(\.exe|\.cmd)?\s+exec\b"),
    ("claude -p", POS + r"[\"']?[^\s;&|\"']*claude(\.exe)?[\"']?\s([^\n;|]*\s)?(-p|--print)\b"),
    ("opencode run", POS + r"[\"']?[^\s;&|\"']*opencode(\.exe)?[\"']?\s+run\b"),
]
LOG = os.path.join(os.environ.get("LOCALAPPDATA") or os.path.join(os.path.expanduser("~"), "AppData", "Local"), "AIAgents", "piece-guard.log")


def log(line):
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + line[:400].replace("\n", " ") + "\n")
    except OSError:
        pass


def as_text(v):
    if isinstance(v, str):
        return v
    if isinstance(v, list):
        return " ".join(as_text(x) for x in v)
    if isinstance(v, dict):
        return " ".join(as_text(x) for x in v.values())
    return ""


def shell_hit(cmd):
    if not cmd or re.search(r"(?i)piece\.ps1", cmd):
        return None
    if re.search(r"(?i)--version\b|--help\b|\b(login|logout)\b", cmd):
        return None
    for name, rx in SHELL_RULES:
        if re.search(rx, cmd):
            return name
    return None


def agent_problems(brief):
    why = []
    if not re.search(r"(?im)^\s*\**files\**\s*:", brief):
        why.append('add a "Files:" line naming the 1-3 files it may touch (or "Files: none - research/read-only")')
    if not re.search(r"(?im)^\s*\**done when\**\s*:", brief):
        why.append('add a "Done when:" line: the one check that proves the piece')
    if len(brief) > 6000:
        why.append(f"brief is {len(brief)} chars (max 6000): that is a whole job, split it")
    return why


def block(reason):
    out = {
        "decision": "block",
        "reason": reason,
        "hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                               "permissionDecisionReason": reason},
    }
    sys.stdout.write(json.dumps(out))
    sys.stderr.write(reason)
    sys.exit(2)


def main():
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except (ValueError, OSError):
        return 0
    tool = str(data.get("tool_name") or data.get("tool") or "")
    ti = data.get("tool_input") or data.get("input") or {}
    log(f"CALL {data.get('hook_event_name', '?')} tool={tool}")
    if os.environ.get("PIECE_GUARD_DEBUG") == "1":
        keys = sorted(ti.keys()) if isinstance(ti, dict) else []
        text_value = next((ti[k] for k in ("command", "cmd", "prompt", "message", "task")
                           if isinstance(ti, dict) and ti.get(k) is not None), ti if isinstance(ti, str) else "")
        log(f"IN tool={tool} tool_input_keys={keys} text_length={len(as_text(text_value))}")
    low = tool.lower()
    if any(k in low for k in ("agent", "spawn", "subagent", "delegate")) and "shell" not in low:
        brief = ti.get("prompt") or ti.get("message") or ti.get("task") or as_text(ti) if isinstance(ti, dict) else as_text(ti)
        why = agent_problems(str(brief))
        if why:
            log(f"BLOCK agent tool={tool}")
            block("piece-guard: BLOCKED subagent. Delegate ONE small piece:\n - " + "\n - ".join(why)
                  + f"\nHeadless coding pieces go through {GATE} instead.")
        return 0
    raw = (ti.get("command") or ti.get("cmd")) if isinstance(ti, dict) else ti
    if raw is None:
        raw = ti
    # An argv list (["pwsh", "-Command", "codex exec ..."]): each element is its own command line.
    parts = [as_text(x) for x in raw] if isinstance(raw, list) else []
    cmd = as_text(raw)
    hit = None if re.search(r"(?i)piece\.ps1", cmd) else next(
        (h for h in (shell_hit(p) for p in parts + [cmd]) if h), None)
    if hit:
        log(f"BLOCK {hit} tool={tool} cmd={cmd[:200]}")
        block(f"piece-guard: BLOCKED direct worker launch ({hit}). Workers get small pieces only, with caps.\n{HOW}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except Exception as e:  # never fail closed on a guard bug
        log(f"ERROR {e!r}")
        sys.exit(0)
