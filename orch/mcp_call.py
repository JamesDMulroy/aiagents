#!/usr/bin/env python3
"""Call one tool of a local stdio MCP server from the command line (used by the orch gateway's `run`).

    python mcp_call.py <server> --list [filter]          tool names (and first line of each description)
    python mcp_call.py <server> --describe <tool>        the tool's input schema
    python mcp_call.py <server> <tool> ['<json args>']   call it; `@file.json` reads the arguments from a file

<server> is a name under mcpServers in ~/.claude.json (for example kicad_boardtooling). Standard library only;
the server is started without a window and stopped by its own PID when the call returns.
"""
import json, os, subprocess, sys, threading
from pathlib import Path

NOWIN = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    name, what, rest = sys.argv[1], sys.argv[2], sys.argv[3:]
    servers = json.loads((Path.home() / ".claude.json").read_text(encoding="utf-8")).get("mcpServers", {})
    if name not in servers:
        sys.exit(f"no MCP server {name!r}; known: {', '.join(servers)}")
    s = servers[name]
    proc = subprocess.Popen([s["command"], *s.get("args", [])], env={**os.environ, **s.get("env", {})},
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            creationflags=NOWIN)
    timer = threading.Timer(float(os.environ.get("MCP_CALL_TIMEOUT", "540")), proc.kill)
    timer.start()
    ids = iter(range(1, 1000))

    def send(method, params=None, notify=False):
        msg = {"jsonrpc": "2.0", "method": method, "params": params or {}}
        if not notify:
            msg["id"] = next(ids)
        proc.stdin.write((json.dumps(msg) + "\n").encode())
        proc.stdin.flush()
        while not notify:
            line = proc.stdout.readline()
            if not line:
                sys.exit(f"{name}: server closed the connection (or timed out)")
            try:
                reply = json.loads(line)
            except ValueError:
                continue
            if reply.get("id") == msg["id"]:
                if "error" in reply:
                    sys.exit(f"{name}: {json.dumps(reply['error'])}")
                return reply["result"]

    try:
        send("initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                            "clientInfo": {"name": "orch-mcp-call", "version": "1"}})
        send("notifications/initialized", notify=True)
        if what in ("--list", "--describe"):
            tools, cursor = [], None
            while True:
                page = send("tools/list", {"cursor": cursor} if cursor else {})
                tools += page["tools"]
                cursor = page.get("nextCursor")
                if not cursor:
                    break
            if what == "--describe":
                found = [t for t in tools if t["name"] == (rest[0] if rest else "")]
                print(json.dumps(found[0], indent=1) if found else f"no tool {rest[:1]}")
            else:
                for t in tools:
                    if not rest or rest[0].lower() in t["name"].lower():
                        print(f"{t['name']}: {(t.get('description') or '').strip().splitlines()[0][:110] if t.get('description') else ''}")
        else:
            raw = rest[0] if rest else "{}"
            if raw.startswith("@"):
                raw = Path(raw[1:]).read_text(encoding="utf-8-sig")
            result = send("tools/call", {"name": what, "arguments": json.loads(raw)})
            for item in result.get("content", []):
                print(item.get("text") if item.get("type") == "text" else f"[{item.get('type')} content]")
            if result.get("isError"):
                sys.exit(1)
    finally:
        timer.cancel()
        try:
            proc.stdin.close()
            proc.wait(5)
        except Exception:
            proc.kill()


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    main()
