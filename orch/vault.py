#!/usr/bin/env python3
"""Login vault for the orch gateway: website and service logins the caller can USE without being shown them.

The caller sees titles, usernames and hosts. Passwords, one-time-code seeds and notes go in and are not handed
back: vault_totp_check and the node fill tools give them to a login form, not to the caller.

vault_use is different, and off unless the owner switches it on (vault_allow_use). It runs the caller's own shell
command with the secret in its environment. The output is blanked of the plain value, which stops a slip, not a
caller who wants the secret: any command can encode it first. Switch it on only for callers you would trust with
the passwords themselves.

What this protects against: a secret landing in a chat, a log or a job file. What it does not: a caller with a
root shell on this host can read the key file and open the store. That needs the vault on its own host.

Settings in /etc/orch/config.json: vault_file "<state_dir>/vault/vault.bin", vault_key_file "/etc/orch/vault.key"
(made on first use, root only), vault_allow_delete false, vault_allow_use false.
"""
import asyncio, base64, hashlib, hmac, json, os, re, secrets, signal, string, struct, sys, time
from pathlib import Path

SECRET_FIELDS = ("password", "totp", "notes")
ALPHABET = string.ascii_letters + string.digits + "-_.!@#%+="


def totp_now(seed: str, at: float | None = None, step: int = 30, digits: int = 6) -> str:
    """RFC 6238 code for a base32 seed."""
    s = re.sub(r"[\s-]", "", seed).upper()
    key = base64.b32decode(s + "=" * (-len(s) % 8))
    mac = hmac.new(key, struct.pack(">Q", int((time.time() if at is None else at) // step)), hashlib.sha1).digest()
    o = mac[-1] & 15
    return str((struct.unpack(">I", mac[o:o + 4])[0] & 0x7FFFFFFF) % 10 ** digits).zfill(digits)


SECRET_SPEC_KEYS = ("fields", "text")          # job fields that carry a secret to a node


def mask_spec(spec: dict) -> dict:
    """A copy of a job spec that is safe to write to the audit log: secrets blanked, file bodies reduced to a size."""
    out = {}
    for k, v in spec.items():
        if k in SECRET_SPEC_KEYS:
            out[k] = "<secret>"
        elif k == "content_b64":
            out[k] = f"<{len(v)} b64 chars>"
        else:
            out[k] = v
    return out


def scrub(text: str, values) -> str:
    """Blank every secret value (and its base64 form) out of text. Short values are skipped: they would blank noise."""
    for v in sorted({v for v in values if v and len(v) >= 4}, key=len, reverse=True):
        text = text.replace(v, "***")
        text = text.replace(base64.b64encode(v.encode()).decode().rstrip("="), "***")
    return text


def host_matches(entry: dict, url: str) -> bool:
    """True when url's host is one of the entry's hosts or a subdomain of one. https only."""
    m = re.match(r"^https://([^/:?#]+)", url.strip().lower())
    if not m:
        return False
    h = m.group(1)
    return any(h == x or h.endswith("." + x) for x in (e.lower().strip(".") for e in entry.get("hosts", [])) if x)


class Vault:
    def __init__(self, path: Path, key_path: Path):
        self.path, self.key_path = Path(path), Path(key_path)

    def _fernet(self):
        from cryptography.fernet import Fernet
        if not self.key_path.exists():
            self.key_path.parent.mkdir(parents=True, exist_ok=True)
            fd = os.open(self.key_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, "wb") as f:
                f.write(Fernet.generate_key())
        return Fernet(self.key_path.read_bytes().strip())

    def load(self) -> dict:
        if not self.path.exists():
            return {"entries": {}, "trash": {}}
        return json.loads(self._fernet().decrypt(self.path.read_bytes()))

    def save(self, data: dict):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        try:
            os.chmod(self.path.parent, 0o700)
        except OSError:
            pass
        tmp = self.path.with_suffix(".new")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(self._fernet().encrypt(json.dumps(data).encode()))
        os.replace(tmp, self.path)

    @staticmethod
    def public(eid: str, e: dict) -> dict:
        """The part of an entry a caller may see."""
        out = {"id": eid, **{k: e.get(k) for k in ("title", "username", "hosts", "tags", "updated", "url")}}
        out.update({"has_" + k: bool(e.get(k)) for k in SECRET_FIELDS})
        return out

    def set(self, eid: str = "", generate_len: int = 0, **fields) -> dict:
        data = self.load()
        if eid and eid not in data["entries"]:
            raise KeyError(eid)
        eid = eid or secrets.token_hex(6)
        e = data["entries"].setdefault(eid, {"created": time.time()})
        for k, v in fields.items():
            if v not in ("", None, []):                      # empty means "leave as it is"
                e[k] = v
        if generate_len:
            e["password"] = "".join(secrets.choice(ALPHABET) for _ in range(max(12, int(generate_len))))
        if not e.get("title"):
            raise ValueError("title is required")
        if e.get("url"):
            url = e["url"]
            if not url.strip().lower().startswith("https://"):
                raise ValueError("url must start with https://")
            if not e.get("hosts"):
                m = re.match(r"^https://([^/:?#]+)", url.strip(), re.I)
                if m:
                    e["hosts"] = [m.group(1).lower()]
            elif not host_matches(e, url):
                raise ValueError("url is not on one of this login's hosts")
        e["updated"] = time.time()
        self.save(data)
        return self.public(eid, e)

    def find(self, query: str = "") -> list:
        q = query.lower().strip()
        rows = [self.public(i, e) for i, e in self.load()["entries"].items()]
        if q:
            rows = [r for r in rows if q in json.dumps([r["id"], r["title"], r["username"], r["hosts"], r["tags"], r["url"]]).lower()]
        return sorted(rows, key=lambda r: (r["title"] or "").lower())

    def get(self, eid: str) -> dict:
        return self.load()["entries"][eid]

    def delete(self, eid: str):
        data = self.load()
        data["trash"][eid] = {**data["entries"].pop(eid), "deleted": time.time()}
        self.save(data)


def open_vault(cfg: dict) -> Vault:
    state = Path(cfg.get("state_dir", "/var/lib/orch"))
    return Vault(Path(cfg.get("vault_file", state / "vault" / "vault.bin")), Path(cfg.get("vault_key_file", "/etc/orch/vault.key")))


def cli(argv: list, cfg: dict, out=None, tty=None) -> int:
    """Owner commands, run by hand at a terminal: `vault.py notes <query>`. Notes have no other way out."""
    out = out or sys.stdout.write
    if len(argv) != 2 or argv[0] != "notes" or not argv[1].strip():
        out("usage: vault.py notes <query>\n")
        return 2
    if not (sys.stdin.isatty() and sys.stdout.isatty() if tty is None else tty):
        out("refused: notes are shown only at a terminal, to a person\n")
        return 3
    v = open_vault(cfg)
    rows = v.find(argv[1])
    if not rows:
        out("no login matches\n")
        return 1
    if len(rows) > 5:
        out(f"{len(rows)} logins match: be more specific\n")
        return 1
    for r in rows:
        notes = str(v.get(r["id"]).get("notes") or "(no notes)")
        out(f"{r['id']}  {r['title']}  {r['username'] or ''}\n" + "".join(f"    {ln}\n" for ln in notes.splitlines()))
    return 0


def register(mcp, cfg: dict, audit, submit_job=None, wait_job=None):
    v = open_vault(cfg)
    allow_delete = bool(cfg.get("vault_allow_delete", False))
    allow_use = bool(cfg.get("vault_allow_use", False))
    cap = int(cfg.get("max_return_chars", 20000))

    @mcp.tool()
    async def vault_list(query: str = "", limit: int = 40, offset: int = 0) -> dict:
        """Find saved logins by title, username, host or tag. Returns total and one page of logins (title, username,
        hosts, tags, which secret parts exist). Never returns a password."""
        rows = v.find(query)
        page = rows[max(0, int(offset)):max(0, int(offset)) + max(1, min(int(limit), 100))]
        return {"total": len(rows), "offset": max(0, int(offset)), "logins": page}

    @mcp.tool()
    async def vault_set(title: str = "", username: str = "", hosts: list[str] | None = None, url: str = "", password: str = "",
                        generate_len: int = 0, totp: str = "", notes: str = "", tags: list[str] | None = None,
                        id: str = "") -> dict:
        """Add a login, or change one (give id). Empty fields are left as they are. generate_len makes a new random
        password without showing it. Secrets are write-only. url is the https sign-in page; it must be on one of the hosts."""
        try:
            r = v.set(id, generate_len, title=title, username=username, hosts=hosts, url=url, password=password, totp=totp,
                      notes=notes, tags=tags)
        except (KeyError, ValueError) as e:
            return {"error": f"{type(e).__name__}: {e}"}
        audit("vault_set", id=r["id"], title=r["title"])
        return r

    @mcp.tool()
    async def vault_delete(id: str) -> dict:
        """Move a login to the vault's trash (owner switch: vault_allow_delete)."""
        if not allow_delete:
            return {"error": "refused: deleting logins is switched off (vault_allow_delete in the gateway settings)"}
        try:
            v.delete(id)
        except KeyError:
            return {"error": "no such login"}
        audit("vault_delete", id=id)
        return {"ok": True}

    @mcp.tool()
    async def vault_use(id: str, command: str, timeout_s: int = 120) -> dict:
        """Run a shell command on the server with a login in its environment: ORCH_USER, ORCH_PASS, ORCH_TOTP (a fresh
        one-time code, when the login has a seed). The plain values are blanked from the output. Owner switch:
        vault_allow_use. Example: curl -s -u "$ORCH_USER:$ORCH_PASS" https://example.com/api"""
        if not allow_use:
            return {"error": "refused: running commands with a login is switched off (vault_allow_use in the gateway settings)"}
        try:
            e = v.get(id)
        except KeyError:
            return {"error": "no such login"}
        env = {**os.environ, "ORCH_USER": e.get("username") or "", "ORCH_PASS": e.get("password") or ""}
        hide = [e.get("password"), e.get("totp"), e.get("notes")]
        if e.get("totp"):
            env["ORCH_TOTP"] = totp_now(e["totp"])
            hide.append(env["ORCH_TOTP"])
        audit("vault_use", id=id, title=e.get("title"), command=scrub(command[:200], hide))
        p = await asyncio.create_subprocess_shell(command, env=env, stdout=asyncio.subprocess.PIPE,
                                                  stderr=asyncio.subprocess.STDOUT, start_new_session=True)
        try:
            out, _ = await asyncio.wait_for(p.communicate(), timeout=max(1, int(timeout_s)))
        except asyncio.TimeoutError:
            try:
                os.killpg(p.pid, signal.SIGKILL)         # the command and what it started: its own session only
            except (AttributeError, ProcessLookupError, PermissionError):
                p.kill()
            return {"error": "timed out"}
        return {"exit": p.returncode, "output": scrub(out.decode("utf-8", "replace"), hide)[-cap:]}

    @mcp.tool()
    async def vault_fill(id: str, node: str, tab: str = "", submit: bool = True) -> dict:
        """Type a saved login into a browser tab on a node, without showing it to you. The tab must already be on an
        https page of one of the login's hosts; anything else is refused. Fills whichever of username, password and
        one-time code have a visible field (so call it again on a second step), then sends the form unless
        submit is false. tab: the DevTools target id; leave empty when exactly one open tab is on the login's site.
        The node needs a browser started with a DevTools port (see the guide)."""
        if submit_job is None or wait_job is None or node == cfg.get("local_node", "server"):
            return {"error": "refused: fill works on a PC node with a browser, not on the server"}
        try:
            e = v.get(id)
        except KeyError:
            return {"error": "no such login"}
        hosts = [h for h in (e.get("hosts") or []) if h]
        if not hosts:
            return {"error": "refused: this login has no hosts saved; add them with vault_set first"}
        fields = {"username": e.get("username") or "", "password": e.get("password") or "",
                  "code": totp_now(e["totp"]) if e.get("totp") else ""}
        audit("vault_fill", id=id, title=e.get("title"), node=node, tab=tab[:64])
        try:
            j = submit_job(node, "fill", {"hosts": hosts, "tab": tab, "submit": bool(submit), "fields": fields})
        except ValueError as err:
            return {"error": str(err)}
        await wait_job(j, 30)
        j.spec.pop("fields", None)                       # the secret does not stay in the job table
        if not j.done.is_set():
            queued = j.status == "queued"
            j.kill = True
            j.finish(124, "timeout")                     # a queued job that is done is never handed to the node
            return {"error": "the node did not answer in 30 seconds" + ("; nothing was sent to the page" if queued
                    else "; the fill may or may not have happened, look at the page")}
        text = scrub(j.log.read_text("utf-8", "replace"), [e.get("password"), e.get("totp"), fields["code"]])[-2000:]
        try:
            return json.loads(text)
        except ValueError:
            return {"error": text or "the node gave no answer"}

    @mcp.tool()
    async def vault_paste(id: str, node: str, window: str, field: str = "password", control: int = -1) -> dict:
        """Put one value of a saved login into a text box of a desktop app on a Windows node, without showing it to
        you. No clipboard, no keystrokes, no focus change. window: part of the window title (must match exactly one
        window). field: username, password or code (a fresh one-time code). A password goes only into a password
        box. control: 0-based index when the window has several boxes of that kind and none has the focus.
        Works on classic Windows text boxes; for a web page use vault_fill, for a command use vault_use."""
        if submit_job is None or wait_job is None or node == cfg.get("local_node", "server"):
            return {"error": "refused: paste works on a Windows PC node, not on the server"}
        if field not in ("username", "password", "code"):
            return {"error": "field is username, password or code"}
        try:
            e = v.get(id)
        except KeyError:
            return {"error": "no such login"}
        text = totp_now(e["totp"]) if field == "code" and e.get("totp") else "" if field == "code" else e.get(field) or ""
        if not text:
            return {"error": f"this login has no {field}"}
        audit("vault_paste", id=id, title=e.get("title"), node=node, window=window[:64], field=field)
        try:
            j = submit_job(node, "paste", {"window": window, "field": field, "control": int(control), "text": text})
        except ValueError as err:
            return {"error": str(err)}
        await wait_job(j, 30)
        j.spec.pop("text", None)                         # the secret does not stay in the job table
        if not j.done.is_set():
            queued = j.status == "queued"
            j.kill = True
            j.finish(124, "timeout")
            return {"error": "the node did not answer in 30 seconds" + ("; nothing was sent" if queued
                    else "; the paste may or may not have happened, look at the window")}
        out = scrub(j.log.read_text("utf-8", "replace"), [e.get("password"), e.get("totp"), text])[-2000:]
        try:
            return json.loads(out)
        except ValueError:
            return {"error": out or "the node gave no answer"}

    return v


if __name__ == "__main__":
    _p = Path("/etc/orch/config.json")
    sys.exit(cli(sys.argv[1:], json.loads(_p.read_text("utf-8")) if _p.exists() else {}))
