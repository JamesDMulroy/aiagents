#!/usr/bin/env python3
"""OAuth sign-in for the orch gateway: the plain address /mcp, opened only by a token the owner approved.

ChatGPT finds everything by itself (MCP authorization spec):
  /.well-known/oauth-protected-resource, /.well-known/oauth-authorization-server   discovery
  /register    dynamic client registration; redirect addresses must be https on an allowed host (chatgpt.com)
  /authorize   the sign-in page: the owner's password, and which account this connection acts as
  /token       authorization code + PKCE (S256), rotating refresh tokens;  /revoke
Access tokens last an hour, refresh tokens 60 days; only their SHA-256 is stored (<state_dir>/oauth.json).
/mcp, /token and /register can also be limited to OpenAI's published address ranges (ip_allow).

Settings, under "oauth" in /etc/orch/config.json (only issuer is required):
  issuer "https://orch.example.com", accounts [names offered on the sign-in page; default: the path-token
  accounts], redirect_hosts ["chatgpt.com", "chat.openai.com"], access_ttl_s, refresh_ttl_s,
  password_file "/etc/orch/password.json", ip_allow "off" | "log" | "enforce" (default "log"),
  prefix_url "https://openai.com/chatgpt-connectors.json", client_ip_header "cf-connecting-ip",
  rate_limits {"/register": [calls, seconds], "/token": [calls, seconds]} per caller address (0 calls = no
  limit), trusted_proxies ["127.0.0.0/8", "::1/128"]: only these may name the caller in client_ip_header.
  Behind a CDN the gateway sees the CDN edge as the caller (the local proxy passes it on), so add the
  CDN's published ranges to trusted_proxies and let only the CDN reach the proxy; otherwise limits are
  counted per edge address, not per caller.

Owner commands (on the server; nothing secret is printed):
  python3 oauth.py set-password     ask for the sign-in password twice and store its scrypt hash
  python3 oauth.py status           password set?, registered clients, live tokens per account
  python3 oauth.py revoke-all       drop every token and client (each ChatGPT account must sign in again)
"""
import asyncio, base64, hashlib, hmac, html, ipaddress, json, os, secrets, sys, time, urllib.request
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse

from starlette.applications import Starlette
from starlette.requests import Request
from starlette.responses import HTMLResponse, JSONResponse, RedirectResponse, Response
from starlette.routing import Route

NO_STORE = {"Cache-Control": "no-store", "Pragma": "no-cache"}
PAGE_HEADERS = {**NO_STORE, "X-Frame-Options": "DENY", "Referrer-Policy": "no-referrer",
                "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'"}
PAGE = """<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Orchestrator sign-in</title><style>
:root{color-scheme:light dark}
body{margin:0;min-height:100vh;display:grid;place-items:center;font:clamp(16px,1.1vw + 12px,26px)/1.5 system-ui,sans-serif;background:Canvas;color:CanvasText}
main{width:min(92vw,34em);padding:1.5em;box-sizing:border-box}
h1{font-size:1.4em;margin:0 0 .6em}
label{display:block;margin:.9em 0 .3em}
input[type=password]{width:100%;box-sizing:border-box;font:inherit;padding:.6em;min-height:44px}
.acct label{display:flex;align-items:center;gap:.6em;min-height:44px;margin:0}
.acct input{width:1.3em;height:1.3em}
button{font:inherit;padding:.6em 1.4em;min-height:44px;margin:1.2em .6em 0 0}
.err{color:#c62828;font-weight:600}.who{word-break:break-word}small{opacity:.75}
</style></head><body><main><h1>Orchestrator sign-in</h1>__BODY__</main></body></html>"""


def _now() -> int:
    return int(time.time())


def _h(s: str) -> str:
    return hashlib.sha256(s.encode()).hexdigest()


def _b64(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def hash_password(password: str, salt: bytes = None, n: int = 2 ** 15) -> dict:
    salt = salt or secrets.token_bytes(16)
    digest = hashlib.scrypt(password.encode(), salt=salt, n=n, r=8, p=1, maxmem=2 ** 27, dklen=32)
    return {"salt": salt.hex(), "n": n, "hash": digest.hex()}


def write_private(path: Path, data: dict):
    tmp = path.with_suffix(path.suffix + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f)
    os.replace(tmp, path)


async def _form(request: Request) -> dict:
    body = await request.body()
    return {k: v[0] for k, v in parse_qs(body[:16384].decode("utf-8", "replace"), keep_blank_values=True).items()}


def _err(code: str, status: int = 400, description: str = "") -> JSONResponse:
    return JSONResponse({"error": code, **({"error_description": description} if description else {})},
                        status_code=status, headers=NO_STORE)


def _page(body: str, status: int = 200) -> HTMLResponse:
    return HTMLResponse(PAGE.replace("__BODY__", body), status_code=status, headers=PAGE_HEADERS)


class OAuth:
    def __init__(self, cfg: dict, state_dir: Path, audit=lambda *a, **k: None):
        o = cfg.get("oauth", {})
        self.issuer = o["issuer"].rstrip("/")
        self.resource = self.issuer + "/mcp"
        self.accounts = o.get("accounts") or sorted(set(cfg.get("accounts", {}).values()))
        self.redirect_hosts = o.get("redirect_hosts", ["chatgpt.com", "chat.openai.com"])
        self.access_ttl = int(o.get("access_ttl_s", 3600))
        self.refresh_ttl = int(o.get("refresh_ttl_s", 60 * 86400))
        self.password_file = Path(o.get("password_file", "/etc/orch/password.json"))
        self.ip_mode = o.get("ip_allow", "log")
        self.prefix_url = o.get("prefix_url", "https://openai.com/chatgpt-connectors.json")
        self.ip_header = o.get("client_ip_header", "cf-connecting-ip").lower().encode()
        self.audit = audit
        self.store = Path(state_dir) / "oauth.json"
        self.prefix_cache = Path(state_dir) / "openai-prefixes.json"
        self.db, self.db_mtime = {"clients": {}, "tokens": {}}, None
        self.pending, self.codes = {}, {}          # short-lived, memory only
        self.fails = []                            # (time, ip) of wrong passwords
        # calls allowed per address: {path: [count, seconds]}; a count of 0 switches that limit off
        self.rate = {"/register": [60, 3600], "/token": [60, 60], **o.get("rate_limits", {})}
        self.proxies = [ipaddress.ip_network(n) for n in o.get("trusted_proxies", ["127.0.0.0/8", "::1/128"])]
        self.rate_notes = {}
        self.calls = {}                            # (path, ip) -> times of recent calls
        self.nets, self.nets_tried, self.ip_noted = [], 0.0, {}
        self._load_nets()
        if not self.nets and self.ip_mode != "off":      # first start: fetch now so nobody is refused for a missing list
            try:
                self._fetch_nets()
                self.nets_tried = time.time()
            except Exception as e:
                audit("oauth_prefix_refresh_failed", account="-", error=str(e)[:200])
        self.app =Starlette(routes=[
            Route("/.well-known/oauth-protected-resource", self.resource_meta),
            Route("/.well-known/oauth-protected-resource/mcp", self.resource_meta),
            Route("/.well-known/oauth-authorization-server", self.server_meta),
            Route("/.well-known/oauth-authorization-server/mcp", self.server_meta),
            Route("/.well-known/openid-configuration", self.server_meta),
            Route("/register", self.register, methods=["POST"]),
            Route("/authorize", self.authorize, methods=["GET", "POST"]),
            Route("/token", self.token, methods=["POST"]),
            Route("/revoke", self.revoke, methods=["POST"]),
        ])
        self.paths = {r.path for r in self.app.routes}

    # ------------------------------------------------------------ storage
    def _reload(self):
        """Pick up changes made by the owner commands (revoke-all) without a restart."""
        try:
            m = self.store.stat().st_mtime_ns
        except FileNotFoundError:
            return
        if m != self.db_mtime:
            self.db = json.loads(self.store.read_text(encoding="utf-8"))
            self.db_mtime = m

    def _save(self):
        now = _now()
        self.db["tokens"] = {k: v for k, v in self.db["tokens"].items() if v["exp"] > now}
        self.db["spent"] = {k: v for k, v in self.db.get("spent", {}).items() if v["exp"] > now}
        write_private(self.store, self.db)
        self.db_mtime = self.store.stat().st_mtime_ns

    def password_ok(self, password: str) -> bool:
        try:
            p = json.loads(self.password_file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return False
        got = hash_password(password, bytes.fromhex(p["salt"]), int(p["n"]))["hash"]
        return hmac.compare_digest(got, p["hash"])

    def account_for(self, token: str):
        """Account name for a live access token, else None."""
        if not token:
            return None
        self._reload()
        rec = self.db["tokens"].get(_h(token))
        return rec["account"] if rec and rec["kind"] == "access" and rec["exp"] > _now() else None

    def _issue(self, account: str, client_id: str) -> JSONResponse:
        access, refresh, now = secrets.token_urlsafe(32), secrets.token_urlsafe(32), _now()
        self.db["tokens"][_h(access)] = {"kind": "access", "account": account, "client": client_id, "exp": now + self.access_ttl}
        self.db["tokens"][_h(refresh)] = {"kind": "refresh", "account": account, "client": client_id, "exp": now + self.refresh_ttl}
        self._save()
        self.audit("oauth_token", account=account, client=client_id)
        return JSONResponse({"access_token": access, "token_type": "Bearer", "expires_in": self.access_ttl,
                             "refresh_token": refresh, "scope": "orch"}, headers=NO_STORE)

    # ------------------------------------------------------------ address allowlist
    def _load_nets(self):
        try:
            rows = json.loads(self.prefix_cache.read_text(encoding="utf-8"))["prefixes"]
            nets = [ipaddress.ip_network(r.get("ipv4Prefix") or r.get("ipv6Prefix")) for r in rows]
            if nets:
                self.nets = nets
        except (OSError, ValueError, KeyError, TypeError):
            pass

    def _fetch_nets(self):
        req = urllib.request.Request(self.prefix_url, headers={"User-Agent": "Mozilla/5.0 (orch-gateway)"})
        with urllib.request.urlopen(req, timeout=20) as r:
            data = json.loads(r.read(2_000_000))
        if len(data.get("prefixes", [])) < 1:
            raise ValueError("empty prefix list")
        write_private(self.prefix_cache, data)
        self._load_nets()

    async def _refresh_nets(self):
        try:
            await asyncio.to_thread(self._fetch_nets)
        except Exception as e:                      # keep the last good list
            self.audit("oauth_prefix_refresh_failed", account="-", error=str(e)[:200])

    async def ip_gate(self, scope, receive, send) -> bool:
        """True = go on. In "enforce" mode a caller outside OpenAI's ranges gets 403 (no list = nobody passes)."""
        if self.ip_mode == "off":
            return True
        if time.time() - self.nets_tried > 6 * 3600:
            self.nets_tried = time.time()
            asyncio.get_running_loop().create_task(self._refresh_nets())
        raw = self._ip(scope)
        try:
            ip = ipaddress.ip_address(raw)
            ok = any(ip in n for n in self.nets if n.version == ip.version)
        except ValueError:
            ok = False
        if ok:
            return True
        if time.time() - self.ip_noted.get(raw, 0) > 3600:      # one audit line per address per hour
            if len(self.ip_noted) > 5000:
                self.ip_noted.clear()
            self.ip_noted[raw] = time.time()
            self.audit("oauth_ip_outside", account="-", ip=raw[:60], path=scope["path"], mode=self.ip_mode)
        if self.ip_mode != "enforce":
            return True
        await Response("forbidden", status_code=403)(scope, receive, send)
        return False

    # ------------------------------------------------------------ call limits
    def _ip(self, scope) -> str:
        """The caller's address. The forwarded header counts only when a trusted proxy sent it and it is a real address."""
        peer = str((scope.get("client") or ["-"])[0])
        try:
            near = ipaddress.ip_address(peer)
            near = getattr(near, "ipv4_mapped", None) or near
            if not any(near in n for n in self.proxies):
                return str(near)
            raw = dict(scope["headers"]).get(self.ip_header, b"").decode("latin-1").strip()
            far = ipaddress.ip_address(raw)
            return str(getattr(far, "ipv4_mapped", None) or far)
        except ValueError:
            return peer

    @staticmethod
    def _bucket(ip: str) -> str:
        """What a limit counts against: an IPv4 address, or the /64 an IPv6 address sits in."""
        try:
            a = ipaddress.ip_address(ip)
        except ValueError:
            return ip
        return ip if a.version == 4 else str(ipaddress.ip_network((int(a) >> 64 << 64, 64)).network_address) + "/64"

    def rate_wait(self, path: str, ip: str, now: float = None) -> int:
        """0 = this call may go on (and is counted); otherwise the seconds until the address may call again."""
        count, window = self.rate.get(path, [0, 0])
        if count <= 0:
            return 0
        now = time.time() if now is None else now
        ip = self._bucket(ip)
        recent = [t for t in self.calls.get((path, ip), []) if now - t < window]
        if len(recent) >= count:
            self.calls[(path, ip)] = recent
            if self.rate_noted(path, ip, now):
                self.audit("oauth_rate_limited", account="-", ip=ip, path=path)
            return max(1, int(window - (now - recent[0])) + 1)
        if len(self.calls) > 5000:                  # bounded: drop addresses with nothing recent, then the oldest half
            self.calls = {k: v for k, v in self.calls.items() if now - v[-1] < self.rate.get(k[0], [0, 0])[1]}
            if len(self.calls) > 5000:
                keep = sorted(self.calls, key=lambda k: self.calls[k][-1])[len(self.calls) // 2:]
                self.calls = {k: self.calls[k] for k in keep}
        self.calls[(path, ip)] = recent + [now]
        return 0

    def rate_noted(self, path: str, ip: str, now: float) -> bool:
        """True once per address, path and hour, so a flood writes one audit line and not thousands."""
        key = (path, ip)
        if now - self.rate_notes.get(key, 0) <= 3600:
            return False
        if len(self.rate_notes) > 5000:
            keep = sorted(self.rate_notes, key=self.rate_notes.get)[len(self.rate_notes) // 2:]
            self.rate_notes = {k: self.rate_notes[k] for k in keep}
        self.rate_notes[key] = now
        return True

    # ------------------------------------------------------------ entry point used by the gateway
    async def route(self, scope, receive, send):
        """None = not an OAuth path; True = answered here; a string = the account allowed through to /mcp."""
        path = scope["path"].rstrip("/") or "/"
        if path == "/mcp":
            if not await self.ip_gate(scope, receive, send):
                return True
            auth = dict(scope["headers"]).get(b"authorization", b"").decode("latin-1")
            who = self.account_for(auth[7:].strip()) if auth[:7].lower() == "bearer " else None
            if who:
                return who
            challenge = f'Bearer resource_metadata="{self.issuer}/.well-known/oauth-protected-resource"'
            if auth:
                challenge += ', error="invalid_token"'
            await JSONResponse({"error": "unauthorized"}, status_code=401,
                               headers={"WWW-Authenticate": challenge})(scope, receive, send)
            return True
        if path not in self.paths:
            return None
        if path in ("/token", "/register") and not await self.ip_gate(scope, receive, send):
            return True
        if path in self.rate:
            wait = self.rate_wait(path, self._ip(scope))
            if wait:
                await JSONResponse({"error": "slow_down", "error_description": "too many calls from this address"},
                                   status_code=429, headers={"Retry-After": str(wait), **NO_STORE})(scope, receive, send)
                return True
        await self.app(dict(scope, path=path, raw_path=path.encode()), receive, send)
        return True

    # ------------------------------------------------------------ discovery
    async def resource_meta(self, request: Request):
        return JSONResponse({"resource": self.resource, "authorization_servers": [self.issuer],
                             "bearer_methods_supported": ["header"], "scopes_supported": ["orch"]})

    async def server_meta(self, request: Request):
        i = self.issuer
        return JSONResponse({
            "issuer": i, "authorization_endpoint": i + "/authorize", "token_endpoint": i + "/token",
            "registration_endpoint": i + "/register", "revocation_endpoint": i + "/revoke",
            "response_types_supported": ["code"], "grant_types_supported": ["authorization_code", "refresh_token"],
            "code_challenge_methods_supported": ["S256"], "scopes_supported": ["orch"],
            "token_endpoint_auth_methods_supported": ["none", "client_secret_post", "client_secret_basic"],
            "authorization_response_iss_parameter_supported": True})

    # ------------------------------------------------------------ client registration
    def _redirect_allowed(self, uri: str) -> bool:
        u = urlparse(uri)
        return u.scheme == "https" and u.hostname in self.redirect_hosts and not u.fragment

    async def register(self, request: Request):
        try:
            body = json.loads((await request.body())[:16384])
            uris = body["redirect_uris"]
            assert isinstance(uris, list) and 0 < len(uris) <= 10 and all(isinstance(u, str) for u in uris)
        except Exception:
            return _err("invalid_client_metadata")
        if not all(self._redirect_allowed(u) for u in uris):
            return _err("invalid_redirect_uri", description=f"redirect addresses must be https on {self.redirect_hosts}")
        self._reload()
        clients, now = self.db["clients"], _now()
        used = {t["client"] for t in self.db["tokens"].values() if t["exp"] > now}
        for cid in [c for c, v in clients.items() if c not in used and now - v["created"] > 86400]:
            del clients[cid]                        # registered but never signed in
        if len(clients) >= 50:
            return _err("temporarily_unavailable", 503, "too many registered clients")
        method = body.get("token_endpoint_auth_method", "none")
        cid, secret = "c_" + secrets.token_urlsafe(16), None
        out = {"client_id": cid, "client_id_issued_at": now, "redirect_uris": uris,
               "client_name": str(body.get("client_name", ""))[:80], "grant_types": ["authorization_code", "refresh_token"],
               "response_types": ["code"], "token_endpoint_auth_method": "none", "scope": "orch"}
        if method in ("client_secret_post", "client_secret_basic"):
            secret = secrets.token_urlsafe(32)
            out.update(client_secret=secret, client_secret_expires_at=0, token_endpoint_auth_method=method)
        clients[cid] = {"name": out["client_name"], "redirect_uris": uris, "secret": _h(secret) if secret else None, "created": now}
        self._save()
        self.audit("oauth_register", account="-", client=cid, name=out["client_name"], redirect=uris[0][:120])
        return JSONResponse(out, status_code=201, headers=NO_STORE)

    def _client_auth(self, request: Request, form: dict):
        """The client making a /token or /revoke call, or None if it is unknown or its secret is wrong."""
        cid, secret = form.get("client_id", ""), form.get("client_secret", "")
        basic = request.headers.get("authorization", "")
        if basic[:6].lower() == "basic ":
            try:
                cid, _, secret = base64.b64decode(basic[6:]).decode().partition(":")
            except Exception:
                return None
        self._reload()
        c = self.db["clients"].get(cid)
        if not c or (c["secret"] and not hmac.compare_digest(c["secret"], _h(secret))):
            return None
        return {"id": cid, **c}

    # ------------------------------------------------------------ sign-in page
    def _form_page(self, req_id: str, p: dict, error: str = "") -> HTMLResponse:
        accounts = "".join(
            f'<label><input type="radio" name="account" value="{html.escape(a)}"{" checked" if i == 0 else ""}> {html.escape(a)}</label>'
            for i, a in enumerate(self.accounts))
        body = (f'<p class="who"><b>{html.escape(p["name"] or "An application")}</b> asks for full control of your machines. '
                f'After approval it returns to <b>{html.escape(urlparse(p["redirect_uri"]).hostname or "")}</b>.</p>'
                '<p><small>Approve only if you pressed Connect in ChatGPT yourself a moment ago.</small></p>'
                + (f'<p class="err">{html.escape(error)}</p>' if error else "") +
                f'<form method="post" action="/authorize"><input type="hidden" name="req" value="{html.escape(req_id)}">'
                f'<label>This connection acts as</label><div class="acct">{accounts}</div>'
                '<label for="pw">Password</label><input id="pw" type="password" name="password" autocomplete="current-password" autofocus>'
                '<button name="action" value="approve">Approve</button><button name="action" value="deny">Deny</button></form>')
        return _page(body)

    def _back(self, p: dict, **params) -> RedirectResponse:
        params = {**params, "iss": self.issuer, **({"state": p["state"]} if p.get("state") else {})}
        sep = "&" if urlparse(p["redirect_uri"]).query else "?"
        return RedirectResponse(p["redirect_uri"] + sep + urlencode(params), status_code=302, headers=NO_STORE)

    async def authorize(self, request: Request):
        now = _now()
        self.pending = {k: v for k, v in self.pending.items() if v["exp"] > now}
        self.codes = {k: v for k, v in self.codes.items() if v["exp"] > now}
        if request.method == "GET":
            q = request.query_params
            self._reload()
            client = self.db["clients"].get(q.get("client_id", ""))
            if not client or q.get("redirect_uri") not in client["redirect_uris"]:
                return _page('<p class="err">Unknown application or return address. Nothing was approved.</p>', 400)
            p = {"client": q["client_id"], "name": client["name"], "redirect_uri": q["redirect_uri"],
                 "state": q.get("state", ""), "challenge": q.get("code_challenge", ""), "exp": now + 600}
            if q.get("response_type") != "code" or not p["challenge"] or q.get("code_challenge_method") != "S256":
                return self._back(p, error="invalid_request", error_description="response_type=code with PKCE S256 is required")
            if not self.password_file.exists():
                return _page('<p class="err">Sign-in is not switched on yet: no password has been set on the server.</p>', 503)
            if len(self.pending) > 200:
                return _page('<p class="err">Too many open sign-in requests. Try again in ten minutes.</p>', 503)
            req_id = secrets.token_urlsafe(24)
            self.pending[req_id] = p
            return self._form_page(req_id, p)

        f = await _form(request)
        req_id = f.get("req", "")
        p = self.pending.get(req_id)
        if not p:
            return _page('<p class="err">This sign-in request has expired. Start again from ChatGPT.</p>', 400)
        if f.get("action") != "approve":
            del self.pending[req_id]
            return self._back(p, error="access_denied")
        ip = self._ip(request.scope)
        self.fails = [(t, a) for t, a in self.fails if now - t < 900]
        if sum(1 for _, a in self.fails if a == ip) >= 5 or len(self.fails) >= 30:
            return _page('<p class="err">Too many wrong passwords. Wait 15 minutes and start again.</p>', 429)
        if f.get("account") not in self.accounts:
            return self._form_page(req_id, p, "Choose which account this connection acts as.")
        if not await asyncio.to_thread(self.password_ok, f.get("password", "")):
            self.fails.append((now, ip))
            self.audit("oauth_signin_failed", account="-", ip=ip[:60], client=p["client"])
            return self._form_page(req_id, p, "Wrong password.")
        del self.pending[req_id]
        code = secrets.token_urlsafe(32)
        self.codes[code] = {"client": p["client"], "redirect_uri": p["redirect_uri"], "challenge": p["challenge"],
                            "account": f["account"], "exp": now + 300}
        self.audit("oauth_signin", account=f["account"], ip=ip[:60], client=p["client"])
        return self._back(p, code=code)

    # ------------------------------------------------------------ tokens
    async def token(self, request: Request):
        f = await _form(request)
        client = self._client_auth(request, f)
        if not client:
            return _err("invalid_client", 401)
        grant = f.get("grant_type")
        if grant == "authorization_code":
            c = self.codes.pop(f.get("code", ""), None)        # one use, even when the rest is wrong
            if (not c or c["exp"] < _now() or c["client"] != client["id"]
                    or f.get("redirect_uri", c["redirect_uri"]) != c["redirect_uri"]):
                return _err("invalid_grant")
            proof = _b64(hashlib.sha256(f.get("code_verifier", "").encode()).digest())
            if not hmac.compare_digest(proof, c["challenge"]):
                return _err("invalid_grant", description="PKCE check failed")
            return self._issue(c["account"], client["id"])
        if grant == "refresh_token":
            self._reload()
            key = _h(f.get("refresh_token", ""))
            rec = self.db["tokens"].pop(key, None)                               # rotated: the old one is gone
            if not rec or rec["kind"] != "refresh" or rec["exp"] < _now() or rec["client"] != client["id"]:
                old = self.db.get("spent", {}).get(key)
                if old:     # a refresh token used twice was copied: end every token of that sign-in
                    self.db["tokens"] = {k: v for k, v in self.db["tokens"].items()
                                         if (v["client"], v["account"]) != (old["client"], old["account"])}
                    self.audit("oauth_refresh_reuse", account=old["account"], client=old["client"])
                if rec or old:
                    self._save()
                return _err("invalid_grant")
            self.db.setdefault("spent", {})[key] = {"client": rec["client"], "account": rec["account"], "exp": rec["exp"]}
            return self._issue(rec["account"], client["id"])
        return _err("unsupported_grant_type")

    async def revoke(self, request: Request):
        f = await _form(request)
        client = self._client_auth(request, f)
        if not client:
            return _err("invalid_client", 401)
        key = _h(f.get("token", ""))
        rec = self.db["tokens"].get(key)
        if rec and rec["client"] == client["id"]:
            del self.db["tokens"][key]
            self._save()
        return Response(status_code=200, headers=NO_STORE)


def main():
    import getpass
    cfg = json.loads(Path(os.environ.get("ORCH_CONFIG", "/etc/orch/config.json")).read_text())
    if "issuer" not in cfg.get("oauth", {}):
        sys.exit('no "oauth": {"issuer": …} in the config')
    o = OAuth(cfg, Path(cfg.get("state_dir", "/var/lib/orch")))
    what = sys.argv[1] if len(sys.argv) > 1 else ""
    if what == "set-password":
        a = getpass.getpass("New sign-in password (12 characters or more): ")
        if len(a) < 12:
            sys.exit("too short; nothing changed")
        if a != getpass.getpass("Again: "):
            sys.exit("the two entries differ; nothing changed")
        write_private(o.password_file, hash_password(a))
        print(f"password stored (scrypt hash) in {o.password_file}; it works at once, no restart needed")
    elif what == "status":
        o._reload()
        live = [t for t in o.db["tokens"].values() if t["exp"] > _now()]
        print(f"issuer {o.issuer}   password set: {o.password_file.exists()}   address check: {o.ip_mode} ({len(o.nets)} ranges)")
        for cid, c in o.db["clients"].items():
            mine = [t for t in live if t["client"] == cid]
            print(f"  client {cid[:10]}…  {c['name'] or '-'}  -> {urlparse(c['redirect_uris'][0]).hostname}  "
                  f"tokens: {len(mine)}  accounts: {sorted({t['account'] for t in mine})}")
    elif what == "revoke-all":
        o.db = {"clients": {}, "tokens": {}}
        o._save()
        print("every token and client removed; each ChatGPT account must sign in again")
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
