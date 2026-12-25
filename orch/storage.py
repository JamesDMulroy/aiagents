#!/usr/bin/env python3
"""Object-storage tools for the orch gateway: the Backblaze B2 buckets, through the rclone remotes that the
projects on this host already use. Keys stay in the rclone config files; no tool returns them.

Settings in /etc/orch/config.json: storage_configs ["/etc/vault/rclone.conf", ...] (rclone config files; every
remote in them is offered), storage_rclone "rclone".
"""
import asyncio, configparser, json, os
from pathlib import Path


def register(mcp, cfg: dict, audit):
    confs = [Path(p) for p in cfg.get("storage_configs", [])]
    rclone = cfg.get("storage_rclone", "rclone")
    cap = int(cfg.get("max_return_chars", 20000))

    def remotes() -> dict:
        """{remote name: (config file, type)}; the first file that defines a name wins."""
        found = {}
        for c in confs:
            ini = configparser.ConfigParser(interpolation=None, strict=False)
            try:
                ini.read(c, encoding="utf-8")
            except (OSError, configparser.Error):
                continue
            for name in ini.sections():
                found.setdefault(name, (c, ini[name].get("type", "?")))
        return found

    def target(remote: str, path: str) -> tuple[Path, str]:
        known = remotes()
        name = remote.strip().rstrip(":")
        if name not in known:
            raise ValueError(f"no storage remote {remote!r}; known: {sorted(known)}")
        if any(c in path for c in "\n\r\0"):
            raise ValueError("bad path")
        return known[name][0], f"{name}:{path.strip().lstrip('/')}"

    async def run(conf: Path, *args, data: bytes | None = None, timeout: int = 120) -> tuple[int, bytes, str]:
        p = await asyncio.create_subprocess_exec(
            rclone, "--config", str(conf), "--low-level-retries", "3", "--retries", "1", *args, cwd="/",
            env={**os.environ, "RCLONE_CONFIG": str(conf)},
            stdin=asyncio.subprocess.PIPE if data is not None else asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
        try:
            out, err = await asyncio.wait_for(p.communicate(data), timeout)
        except asyncio.TimeoutError:
            p.kill()
            return 124, b"", "rclone: timed out"
        return p.returncode, out, err.decode("utf-8", "replace")[-600:]

    @mcp.tool()
    async def b2_remotes() -> list:
        """List the storage remotes (Backblaze B2) and the buckets each key can see. Use the b2_* tools for
        listing and small files; for bulk copies run `rclone --config <config> ...` on the server with run()."""
        audit("b2_remotes")
        rows = []
        for name, (conf, kind) in sorted(remotes().items()):
            code, out, err = await run(conf, "lsjson", f"{name}:", timeout=40)
            try:
                buckets = sorted(e["Path"] for e in json.loads(out)) if code == 0 else None
            except ValueError:
                buckets = None
            rows.append({"remote": name, "type": kind, "config": str(conf),
                         **({"buckets": buckets} if buckets is not None else {"error": err[-200:]})})
        return rows

    @mcp.tool()
    async def b2_list(remote: str, path: str = "", recursive: bool = False, max_entries: int = 200, offset: int = 0) -> dict:
        """List a bucket or folder: path is `<bucket>/<folder>`. Each entry: path, size, modified, dir."""
        audit("b2_list", remote=remote, path=path)
        conf, where = target(remote, path)
        code, out, err = await run(conf, "lsjson", *(["-R"] if recursive else []), where)
        if code != 0:
            return {"error": err}
        rows = [{"path": e["Path"], "size": e.get("Size", 0), "modified": e.get("ModTime", "")[:19],
                 **({"dir": True} if e.get("IsDir") else {})} for e in json.loads(out)]
        n = min(int(max_entries), 1000)
        part = rows[offset:offset + n]
        return {"total": len(rows), "entries": part,
                **({"truncated": True, "next_offset": offset + n} if offset + n < len(rows) else {})}

    @mcp.tool()
    async def b2_get(remote: str, path: str, offset: int = 0, max_bytes: int = 20000) -> dict:
        """Read a text object (`<bucket>/<key>`), up to 200000 bytes per call from byte `offset`."""
        audit("b2_get", remote=remote, path=path)
        conf, where = target(remote, path)
        n = min(int(max_bytes), 200000)
        code, out, err = await run(conf, "cat", "--offset", str(int(offset)), "--count", str(n), where)
        if code != 0 or (not out and err):
            return {"error": err}
        return {"path": path, "bytes": len(out), "content": out.decode("utf-8", "replace")[:max(cap, n)]}

    @mcp.tool()
    async def b2_put(remote: str, path: str, content: str) -> dict:
        """Write a text object (`<bucket>/<key>`), replacing any object with that name. B2 keeps the old
        version. Fails if this remote's key is read-only."""
        audit("b2_put", remote=remote, path=path, chars=len(content))
        conf, where = target(remote, path)
        if where.endswith(":") or where.endswith("/"):
            return {"error": "path must name an object: <bucket>/<key>"}
        code, _, err = await run(conf, "rcat", where, data=content.encode("utf-8"))
        return {"path": path, "bytes": len(content.encode("utf-8"))} if code == 0 else {"error": err}
