#!/usr/bin/env python3
"""Run the kicad-ai-tools MCP server on Linux over local HTTP (unit kicad-mcp.service, projects-kicad.slice).

The server is Windows-first: tool groups that cannot load here (the L4 private-desktop layer needs Win32) are
left out and listed by the extra tool `server_port_status`; every other group is registered exactly as
kicad_mcp.workflow_server does it. Settings come from the environment: KICAD_MCP_HOST (127.0.0.1),
KICAD_MCP_PORT (8711), plus the kicad-ai-tools variables (KICAD_AI_TOOLS_CONFIG and friends).
"""
import importlib, importlib.util, logging, os

from mcp.server.fastmcp import FastMCP

GROUPS = [  # (module under kicad_mcp.tools, register function, takes the job runner)
    ("workflow_tools", "register_workflow_tools", True), ("schematic_tools", "register_schematic_tools", True),
    ("v8_section_tools", "register_v8_section_tools", False), ("v8_cd2_tools", "register_v8_cd2_tools", False),
    ("v8_cd3_tools", "register_v8_cd3_tools", False), ("v8_cd4_tools", "register_v8_cd4_tools", False),
    ("v8_cd6_tools", "register_v8_cd6_tools", False), ("v8_con_tools", "register_v8_con_tools", False),
    ("cd6_coupon_tools", "register_cd6_coupon_tools", False),
    ("full_capability_tools", "register_full_capability_tools", False), ("cli_tools", "register_cli_tools", False),
    ("l4_tools", "register_l4_tools", False), ("adaptive_tools", "register_adaptive_tools", False),
    ("ipc_tools", "register_ipc_tools", False), ("fallback_tools", "register_fallback_tools", False),
    ("function_fallbacks", "register_function_fallback_tools", False),
]


def use_posix_runtime():
    """Put kicad_posixproc where the server looks for its Win32 process runtime (the source stays untouched)."""
    import sys
    import kicad_mcp.utils as utils
    import kicad_posixproc
    from kicad_mcp.utils import workflow_jobs
    sys.modules["kicad_mcp.utils.winproc"] = utils.winproc = kicad_posixproc

    def fresh():                                            # one private copy per WorkflowJobs, as on Windows
        spec = importlib.util.spec_from_file_location("workflow_jobs_posixproc", kicad_posixproc.__file__)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module
    workflow_jobs._runtime = fresh


def create_server():
    if os.name != "nt":
        use_posix_runtime()
    from kicad_mcp.utils.workflow_jobs import WorkflowJobs
    server = FastMCP("kicad-ai-tools", host=os.environ.get("KICAD_MCP_HOST", "127.0.0.1"),
                     port=int(os.environ.get("KICAD_MCP_PORT", "8711")))
    jobs = server._workflow_jobs = WorkflowJobs()
    loaded, skipped = [], {}
    for module, func, wants_jobs in GROUPS:
        try:
            register = getattr(importlib.import_module(f"kicad_mcp.tools.{module}"), func)
            register(server, jobs) if wants_jobs else register(server)
            loaded.append(module)
        except Exception as exc:                            # a Windows-only group: leave it out, keep the rest
            skipped[module] = f"{type(exc).__name__}: {exc}"
            logging.warning("tool group %s not loaded: %s", module, skipped[module])

    @server.tool()
    def server_port_status() -> dict:
        """Which tool groups of kicad-ai-tools run on this Linux server and which were left out (and why)."""
        return {"platform": "linux", "loaded": loaded, "not_loaded": skipped}

    return server


def main():
    logging.basicConfig(level=logging.INFO)
    from kicad_mcp.adaptive_editor import kicad_env
    try:
        os.environ["PATH"] = str(kicad_env.kicad_cli().parent) + os.pathsep + os.environ.get("PATH", "")
    except Exception as exc:
        logging.warning("KiCad unavailable: %s", exc)
    from kicad_mcp.utils.secure_subprocess import close_owned_processes
    from kicad_mcp.utils.temp_cleanup import sweep_stale
    logging.info("Stale temporary cleanup: %s", sweep_stale())
    server = create_server()
    try:
        server.run(transport="streamable-http")
    finally:
        server._workflow_jobs.close()
        close_owned_processes()


if __name__ == "__main__":
    main()
