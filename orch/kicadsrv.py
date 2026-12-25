#!/usr/bin/env python3
"""KiCad tools for the orch gateway: the kicad-ai-tools MCP server that runs on this host (kicad-mcp.service,
projects-kicad.slice, KiCad 10 with BoardTooling, the rules and the routing tools) passed through as three tools.

Settings in /etc/orch/config.json: kicad_mcp_url "http://127.0.0.1:8711/mcp", kicad_call_timeout 600 (seconds).
"""
import asyncio, json

from mcp import ClientSession
from mcp.client.streamable_http import streamablehttp_client


def register(mcp, cfg: dict, audit):
    url = cfg.get("kicad_mcp_url", "http://127.0.0.1:8711/mcp")
    cap = int(cfg.get("max_return_chars", 20000))
    limit = float(cfg.get("kicad_call_timeout", 600))

    async def with_session(work):
        try:
            async with asyncio.timeout(limit):
                async with streamablehttp_client(url) as (read, write, _):
                    async with ClientSession(read, write) as session:
                        await session.initialize()
                        return await work(session)
        except TimeoutError:
            return {"error": f"no answer from the KiCad server in {limit:.0f} s; long work belongs in its job tools "
                             "(start_*_job / job_start, then *_job_status)"}
        except BaseException as exc:                       # the client reports a refused connection as a group
            if isinstance(exc, (KeyboardInterrupt, SystemExit, asyncio.CancelledError)):
                raise
            return {"error": f"KiCad server unreachable at {url} ({type(exc).__name__}); on node server: "
                             "systemctl status kicad-mcp.service"}

    @mcp.tool()
    async def kicad_tools(filter: str = "") -> dict:
        """List the KiCad tools on the server (name + first line of the description). `filter` keeps the names
        or descriptions that contain it. Then kicad_describe(tool) for the arguments and kicad_call to run one.
        Start with kicad_call("server_port_status") and kicad_call("boardtooling_capabilities")."""
        async def work(session):
            tools, needle = (await session.list_tools()).tools, filter.lower()
            rows = [{"name": t.name, "about": (t.description or "").strip().split("\n")[0][:160]} for t in tools
                    if needle in t.name.lower() or needle in (t.description or "").lower()]
            return {"count": len(rows), "of": len(tools), "tools": rows}
        audit("kicad_tools", filter=filter)
        return await with_session(work)

    @mcp.tool()
    async def kicad_describe(tool: str) -> dict:
        """The full description and argument schema of one KiCad tool."""
        async def work(session):
            for t in (await session.list_tools()).tools:
                if t.name == tool:
                    return {"name": t.name, "description": t.description, "arguments": t.inputSchema}
            return {"error": f"no KiCad tool named {tool!r}; see kicad_tools"}
        audit("kicad_describe", tool=tool)
        return await with_session(work)

    @mcp.tool()
    async def kicad_call(tool: str, arguments: dict | None = None) -> dict:
        """Run one KiCad tool on the server and return its result. Paths are paths on the server; guide() says where
        boards and tooling live. A long result is cut;
        the tools that write files say where."""
        async def work(session):
            result = await session.call_tool(tool, arguments or {})
            text = "\n".join(c.text for c in result.content if getattr(c, "text", None))
            out = {"is_error": bool(result.isError)}
            try:
                if len(text) <= cap:
                    return {**out, "result": json.loads(text)}
            except ValueError:
                pass
            return {**out, "text": text[:cap], **({"truncated": True, "total_chars": len(text)} if len(text) > cap else {})}
        audit("kicad_call", tool=tool)
        return await with_session(work)
