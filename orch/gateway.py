#!/usr/bin/env python3
"""orch gateway - one MCP endpoint through which an outside orchestrator (ChatGPT) drives every machine.

  ChatGPT --https--> /mcp                     MCP tools behind OAuth sign-in (orch/oauth.py), when "oauth" is set
  ChatGPT --https--> /k/<account token>/mcp   the same tools by a token in the address; only when "path_tokens" is true
  node agents --https--> /node/<node token>/… long-poll channel; each PC dials OUT, nothing listens on a PC

The node "server" is this host (commands run here, as the service user). Every other node is a machine
running orch/node_agent.py. Settings: /etc/orch/config.json (see config.example.json). Nothing is hard-coded.
Every tool call is appended to the audit log with the calling account.
"""
import asyncio, base64, contextvars, json, os, secrets, signal, sys, time
from pathlib import Path

from mcp.server.fastmcp import FastMCP
from mcp.server.transport_security import TransportSecuritySettings
from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import JSONResponse, Response
from starlette.routing import Route
import apikeys                              # static API keys: Authorization: Bearer sk-orch-...

CONFIG = Path(os.environ.get("ORCH_CONFIG", "/etc/orch/config.json"))
cfg = json.loads(CONFIG.read_text())
ACCOUNTS: dict = cfg["accounts"]          # token -> account name
NODE_TOKENS: dict = cfg["nodes"]          # token -> node name
STATE = Path(cfg.get("state_dir", "/var/lib/orch"))
AUDIT = Path(cfg.get("audit_log", "/var/log/orch/audit.jsonl"))
GUIDE = Path(cfg.get("guide", "/etc/orch/GUIDE.md"))
LOCAL = cfg.get("local_node", "server")
MAX_RETURN = int(cfg.get("max_return_chars", 20000))
(STATE / "jobs").mkdir(parents=True, exist_ok=True)
AUDIT.parent.mkdir(parents=True, exist_ok=True)

PATH_TOKENS = bool(cfg.get("path_tokens", False))  # true = /k/<token>/mcp is open as well as the OAuth /mcp (off unless set)
API_KEYS_FILE = cfg.get("api_keys_file", "/etc/orch/apikeys.json")  # Bearer sk-orch-… store; re-read per request
# The node register: {token: node name}, merged over cfg["nodes"] and re-read when it changes, so a new
# machine joins by adding one line here and starting its node agent; the gateway is not restarted.
NODES_FILE = Path(cfg.get("nodes_file", "/etc/orch/nodes.json"))
_nodes_seen = {"mtime": None, "tokens": dict(NODE_TOKENS)}
# Local jobs run in their own systemd scope (own memory cap, killed before the gateway on OOM), so a heavy
# job can never starve or take down the gateway. {"slice": "orch-jobs.slice", "memory_max": "3G",
# "oom_score_adj": 500}; leave it out to run jobs as plain children.
JOB_SCOPE: dict = cfg.get("job_scope") or {}


def node_tokens() -> dict:
    try:
        mtime = NODES_FILE.stat().st_mtime
    except OSError:
        mtime = None
    if mtime != _nodes_seen["mtime"]:
        extra = {}
        if mtime is not None:
            try:
                extra = json.loads(NODES_FILE.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                return _nodes_seen["tokens"]      # half-written file: keep the last good register
        _nodes_seen.update(mtime=mtime, tokens={**NODE_TOKENS, **extra})
    return _nodes_seen["tokens"]

account = contextvars.ContextVar("account", default="-")


def audit(event: str, **fields):
    row = {"t": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "account": account.get(), "event": event, **fields}
    with AUDIT.open("a", encoding="utf-8") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


class Job:
    def __init__(self, node: str, kind: str, spec: dict):
        self.id = time.strftime("%m%d%H%M%S") + "-" + secrets.token_hex(3)
        self.node, self.kind, self.spec = node, kind, spec
        self.status, self.exit_code = "queued", None
        self.created, self.ended = time.time(), None
        self.log = STATE / "jobs" / f"{self.id}.log"
        self.log.write_bytes(b"")
        self.done = asyncio.Event()
        self.kill = False
        self.proc = None

    def finish(self, code, status=None):
        if self.done.is_set():
            return
        self.exit_code, self.ended = code, time.time()
        self.status = status or ("killed" if self.kill else "done" if code == 0 else "failed")
        self.done.set()
        audit("job_end", job=self.id, node=self.node, status=self.status, exit_code=code)

    def view(self, tail_chars=MAX_RETURN, offset=None) -> dict:
        size = self.log.stat().st_size
        with self.log.open("rb") as f:
            if offset is None:
                f.seek(max(0, size - tail_chars))
            else:
                f.seek(min(offset, size))
            data = f.read(tail_chars)
            pos = f.tell()
        return {"job_id": self.id, "node": self.node, "status": self.status, "exit_code": self.exit_code,
                "seconds": round((self.ended or time.time()) - self.created, 1), "output_bytes": size,
                "next_offset": pos, "output": data.decode("utf-8", "replace")}


JOBS: dict[str, Job] = {}
QUEUES: dict[str, asyncio.Queue] = {}
SEEN: dict[str, dict] = {}


def queues() -> dict[str, asyncio.Queue]:
    """One queue per registered node; a node added to the register gets its queue on first use."""
    for n in node_tokens().values():
        QUEUES.setdefault(n, asyncio.Queue())
    return QUEUES


def local_argv(command: str) -> list[str]:
    if not JOB_SCOPE:
        return ["bash", "-lc", command]
    adj = int(JOB_SCOPE.get("oom_score_adj", 500))
    # systemd-run --scope execs the command in place, so the PID (and its process group) stay ours to kill
    return ["systemd-run", "--scope", "--quiet", "--collect", f"--slice={JOB_SCOPE.get('slice', 'orch-jobs.slice')}",
            "-p", f"MemoryMax={JOB_SCOPE.get('memory_max', '3G')}", "-p", "MemorySwapMax=0",
            "bash", "-c", f'echo {adj} > /proc/self/oom_score_adj 2>/dev/null; exec bash -lc "$0"', command]


async def run_local(job: Job):
    """Run an exec job on this host."""
    spec = job.spec
    job.status = "running"
    with job.log.open("ab") as out:
        try:
            job.proc = await asyncio.create_subprocess_exec(
                *local_argv(spec["command"]), cwd=spec.get("cwd") or None,
                stdin=asyncio.subprocess.DEVNULL, stdout=out, stderr=asyncio.subprocess.STDOUT, start_new_session=True)
        except Exception as e:  # bad cwd and the like
            out.write(f"orch: could not start: {e}\n".encode())
            return job.finish(127)
        try:
            code = await asyncio.wait_for(job.proc.wait(), spec.get("timeout_s", 600))
            job.finish(code)
        except asyncio.TimeoutError:
            kill_local(job)
            out.write(b"\norch: timed out, killed\n")
            job.finish(124, "timeout")


def kill_local(job: Job):
    if job.proc and job.proc.returncode is None:
        try:
            os.killpg(job.proc.pid, signal.SIGKILL)  # its own process group only
        except ProcessLookupError:
            pass


def submit(node: str, kind: str, spec: dict) -> Job:
    if node != LOCAL and node not in queues():
        raise ValueError(f"unknown node {node!r}; known: {[LOCAL, *queues()]}")
    job = Job(node, kind, spec)
    JOBS[job.id] = job
    audit("job_start", job=job.id, node=node, kind=kind, spec=vault.mask_spec(spec))
    if node == LOCAL:
        asyncio.get_running_loop().create_task(run_local(job))
    else:
        QUEUES[node].put_nowait(job)
    return job


async def wait(job: Job, seconds: float):
    try:
        await asyncio.wait_for(job.done.wait(), max(0.0, seconds))
    except asyncio.TimeoutError:
        pass


# ---------------------------------------------------------------- MCP tools
mcp = FastMCP(
    "orch",
    instructions=cfg.get("instructions") or (
        "Gateway to the owner's machines. Call guide() first: it says what lives where and the house rules. "
        "run() starts a command on a node; long commands keep running as jobs you poll with job()."),
    stateless_http=True, json_response=True,
    transport_security=TransportSecuritySettings(enable_dns_rebinding_protection=False),
)


@mcp.tool()
async def guide() -> str:
    """Read this first. Map of the machines, repositories, harness commands and rules."""
    audit("guide")
    return GUIDE.read_text(encoding="utf-8") if GUIDE.exists() else "No guide installed yet."


@mcp.tool()
async def nodes() -> dict:
    """List the machines you can act on and whether each is online right now."""
    now = time.time()
    out = {LOCAL: {"online": True, "os": "linux", "shell": "bash"}}
    for name in queues():
        s = SEEN.get(name)
        out[name] = {"online": bool(s and now - s["t"] < 90), "last_seen_s": round(now - s["t"]) if s else None,
                     **({k: s[k] for k in ("os", "host", "shell") if k in s} if s else {})}
    return out


@mcp.tool()
async def run(node: str, command: str, cwd: str = "", shell: str = "", timeout_s: int = 600, wait_s: int = 40) -> dict:
    """Run a shell command on a node and return its output.

    node: a name from nodes(). On the server the shell is bash. On a Windows PC the default is PowerShell 7;
    pass shell="bash" (Git Bash) or shell="cmd" for another. cwd: working directory (optional).
    timeout_s: the command is killed after this long (raise it for builds). wait_s (max 50): how long this call
    waits; if the command is still running you get status "running" and a job_id to poll with job().
    Output is the tail (last 20000 characters); use job(offset=…) to read more.
    """
    job = submit(node, "exec", {"command": command, "cwd": cwd, "shell": shell, "timeout_s": int(timeout_s)})
    await wait(job, min(int(wait_s), 50))
    return job.view()


@mcp.tool()
async def job(job_id: str, wait_s: int = 0, offset: int = -1) -> dict:
    """Status and output of a job. wait_s (max 50) waits for it to end. offset>=0 reads output from that byte
    (use next_offset from the previous call to follow a long job); the default returns the tail."""
    j = JOBS.get(job_id)
    if not j:
        return {"error": f"no job {job_id} (jobs are forgotten when the gateway restarts)"}
    await wait(j, min(int(wait_s), 50))
    return j.view(offset=None if offset < 0 else offset)


@mcp.tool()
async def jobs(active_only: bool = True) -> list:
    """List jobs (newest first), by default only those still queued or running."""
    rows = [{"job_id": j.id, "node": j.node, "kind": j.kind, "status": j.status, "exit_code": j.exit_code,
             "command": str(j.spec.get("command", j.spec.get("path", "")))[:160]}
            for j in JOBS.values() if not active_only or not j.done.is_set()]
    return rows[::-1][:100]


@mcp.tool()
async def job_kill(job_id: str) -> dict:
    """Stop a running job (the command and its child processes)."""
    j = JOBS.get(job_id)
    if not j:
        return {"error": f"no job {job_id}"}
    j.kill = True
    audit("job_kill", job=job_id)
    if j.node == LOCAL:
        kill_local(j)
    elif j.status == "queued":
        j.finish(137)
    await wait(j, 10)
    return j.view(2000)


@mcp.tool()
async def read_file(node: str, path: str, offset: int = 0, max_bytes: int = 60000) -> dict:
    """Read a text file from a node (up to 200000 bytes per call, from byte `offset`)."""
    spec = {"path": path, "offset": int(offset), "max_bytes": min(int(max_bytes), 200000)}
    if node == LOCAL:
        audit("read_file", node=node, path=path)
        try:
            with open(path, "rb") as f:
                size = f.seek(0, 2)
                f.seek(spec["offset"])
                data = f.read(spec["max_bytes"])
            return {"path": path, "size": size, "content": data.decode("utf-8", "replace")}
        except OSError as e:
            return {"error": str(e)}
    j = submit(node, "read", spec)
    await wait(j, 50)
    if j.status != "done":
        return {"error": j.view(2000)}
    return {"path": path, "content": j.log.read_bytes().decode("utf-8", "replace")}


@mcp.tool()
async def write_file(node: str, path: str, content: str, append: bool = False) -> dict:
    """Write (or append) a UTF-8 text file on a node, creating parent folders. Overwrites without asking."""
    data = content.encode("utf-8")
    if node == LOCAL:
        audit("write_file", node=node, path=path, bytes=len(data), append=append)
        try:
            Path(path).parent.mkdir(parents=True, exist_ok=True)
            with open(path, "ab" if append else "wb") as f:
                f.write(data)
            return {"path": path, "bytes": len(data)}
        except OSError as e:
            return {"error": str(e)}
    j = submit(node, "write", {"path": path, "append": append, "content_b64": base64.b64encode(data).decode()})
    await wait(j, 50)
    return {"path": path, "bytes": len(data)} if j.status == "done" else {"error": j.view(2000)}


# ---------------------------------------------------------------- node channel
def node_job(request: Request):
    j = JOBS.get(request.path_params["job"])
    return j if j and j.node == request.state.node else None


async def node_poll(request: Request):
    name = request.state.node
    SEEN[name] = {"t": time.time(), **{k: request.query_params[k] for k in ("os", "host", "shell") if k in request.query_params}}
    try:
        j = await asyncio.wait_for(queues()[name].get(), 25)
    except asyncio.TimeoutError:
        return Response(status_code=204)
    if j.done.is_set():      # killed while queued
        return Response(status_code=204)
    j.status = "running"
    return JSONResponse({"id": j.id, "kind": j.kind, **j.spec})


async def node_out(request: Request):
    j = node_job(request)
    if not j:
        return JSONResponse({"kill": True})
    body = await request.body()
    if body:
        with j.log.open("ab") as f:
            f.write(body)
    SEEN.setdefault(request.state.node, {})["t"] = time.time()
    return JSONResponse({"kill": j.kill})


async def node_done(request: Request):
    j = node_job(request)
    if j:
        j.finish(int(request.query_params.get("code", "1")))
    return JSONResponse({})


node_app = Starlette(routes=[
    Route("/poll", node_poll),
    Route("/out/{job}", node_out, methods=["POST"]),
    Route("/done/{job}", node_done, methods=["POST"]),
])
sys.path.insert(0, str(Path(__file__).resolve().parent))
import repos                                           # repo_* tools: the Git repositories, read directly
repos.register(mcp, cfg, audit, account.get)
import storage                                         # b2_* tools: the B2 buckets, through the hosts' rclone remotes
storage.register(mcp, cfg, audit)
import cloud                                           # the cloud provider APIs, token added here
cloud.register(mcp, cfg, audit)
import kicadsrv                                        # kicad_*: the KiCad MCP server on this host (kicad-mcp.service)
kicadsrv.register(mcp, cfg, audit)
import googlesrv                                       # google_*/gmail_*/calendar_*/drive_*: Gmail, Calendar, Drive
googlesrv.register(mcp, cfg, audit)
import vault                                           # vault_*: saved logins the caller can use without being shown them
vault.register(mcp, cfg, audit, submit_job=submit, wait_job=wait)
import signup_mail                                     # signup_mail: codes and links from the sign-up mailbox
signup_mail.register(mcp, cfg, audit)
mcp_app = mcp.streamable_http_app()

OAUTH = None
if cfg.get("oauth", {}).get("issuer"):
    from oauth import OAuth
    OAUTH = OAuth(cfg, STATE, audit)


async def not_found(send):
    await send({"type": "http.response.start", "status": 404, "headers": [(b"content-type", b"text/plain")]})
    await send({"type": "http.response.body", "body": b"not found"})


def _bearer(scope):
    """Return the Authorization: Bearer token (str) or None."""
    for k, v in scope.get("headers", []):
        if k == b"authorization":
            val = v.decode("latin-1")
            if val[:7].lower() == "bearer ":
                return val[7:].strip()
    return None


async def app(scope, receive, send):
    """/mcp with an OAuth token, or /k/<account token>/… -> MCP;  /node/<node token>/… -> node channel;  else 404."""
    if scope["type"] == "lifespan":
        return await mcp_app(scope, receive, send)
    if scope["type"] != "http":
        return
    tok = _bearer(scope)                         # any client: Authorization: Bearer sk-orch-…  -> MCP at /mcp
    if tok and tok[:8] == "sk-orch-":
        kid = apikeys.verify_key(tok, apikeys.load_store(API_KEYS_FILE))
        if kid:
            account.set("apikey:" + kid)
            inner = dict(scope, path="/mcp", raw_path=b"/mcp")
            return await mcp_app(inner, receive, send)
        audit("auth_reject", reason="bad_api_key")
        return await not_found(send)
    if OAUTH:
        who = await OAUTH.route(scope, receive, send)   # None: not OAuth's; True: answered; str: account for /mcp
        if who is True:
            return
        if who:
            account.set(who)
            return await mcp_app(dict(scope, path="/mcp", raw_path=b"/mcp"), receive, send)
    parts = scope["path"].split("/", 3)          # '', 'k'|'node', token, rest
    if len(parts) == 4:
        kind, token, rest = parts[1], parts[2], "/" + parts[3]
        table = (ACCOUNTS if PATH_TOKENS else {}) if kind == "k" else node_tokens() if kind == "node" else {}
        name = next((v for k, v in table.items() if secrets.compare_digest(k.encode(), token.encode())), None)
        if name:
            inner = dict(scope, path=rest, raw_path=rest.encode())
            if kind == "k":
                account.set(name)
                return await mcp_app(inner, receive, send)
            inner["state"] = {"node": name}
            return await node_app(inner, receive, send)
    await not_found(send)


if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host=cfg.get("listen_host", "127.0.0.1"), port=int(cfg.get("listen_port", 8700)),
                log_level="warning", proxy_headers=True, forwarded_allow_ips="127.0.0.1")
