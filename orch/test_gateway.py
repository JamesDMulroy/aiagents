#!/usr/bin/env python3
"""End-to-end test of the orch gateway on a spare port with throwaway settings: OAuth sign-in, the address
allowlist, the path-token route and the repo_* tools. Run it with the gateway's own Python:

    <gateway folder>/venv/bin/python test_gateway.py        (exit code 0 = every check passed)
"""
import base64, hashlib, http.server, json, os, re, secrets, socket, subprocess, sys, tempfile, threading, time
import urllib.error, urllib.request
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import oauth

GOOD_IP, BAD_IP = "203.0.113.7", "198.51.100.9"
fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f"   [{detail}]" if detail and not ok else ""))
    if not ok:
        fails.append(name)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


opener = urllib.request.build_opener(NoRedirect)


def call(base, path, data=None, headers=None, ip=GOOD_IP, as_json=False):
    """-> (status, headers, body text). data: dict = form (or JSON with as_json)."""
    h = {"cf-connecting-ip": ip, **(headers or {})}
    body = None
    if data is not None:
        body = json.dumps(data).encode() if as_json else urlencode(data).encode()
        h["Content-Type"] = "application/json" if as_json else "application/x-www-form-urlencoded"
    try:
        with opener.open(urllib.request.Request(base + path, data=body, headers=h), timeout=30) as r:
            return r.status, r.headers, r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, e.headers, e.read().decode()


def mcp(base, path, method, params=None, token=None, ip=GOOD_IP):
    h = {"Accept": "application/json, text/event-stream", **({"Authorization": f"Bearer {token}"} if token else {})}
    s, hd, b = call(base, path, {"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}, h, ip, as_json=True)
    return s, hd, (json.loads(b) if s == 200 else b)


def tool(base, path, name, args, token=None):
    s, _, r = mcp(base, path, "tools/call", {"name": name, "arguments": args}, token)
    if s != 200:
        return {"http": s}
    res = r["result"]
    if res.get("isError"):
        return {"error": res["content"][0]["text"]}
    if res.get("structuredContent"):
        return res["structuredContent"]
    try:
        rows = [json.loads(c["text"]) for c in res["content"]]
    except ValueError:
        return {"result": res["content"][0]["text"]}
    return rows[0] if len(rows) == 1 and isinstance(rows[0], dict) and "default_branch" not in rows[0] else {"result": rows}


def sh(*cmd, cwd=None):
    subprocess.run(cmd, cwd=cwd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main():
    tmp = Path(tempfile.mkdtemp(prefix="orch-test-"))
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    base = f"http://127.0.0.1:{port}"
    password = secrets.token_urlsafe(12)
    (tmp / "prefixes.json").write_text(json.dumps({"prefixes": [{"ipv4Prefix": "203.0.113.0/24"}]}))
    (tmp / "guide.md").write_text("test guide")
    bare = tmp / "repos" / "own" / "demo.git"
    bare.parent.mkdir(parents=True)
    sh("git", "init", "-q", "--bare", "-b", "main", str(bare))
    sh("git", "clone", "-q", str(bare), str(tmp / "seed"))
    (tmp / "seed" / "src").mkdir()
    (tmp / "seed" / "src" / "a.py").write_text("def hello():\n    return 'needle'\n")
    for c in (["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "-m", "first"], ["push", "-q", "origin", "HEAD:main"]):
        sh("git", *c, cwd=tmp / "seed")
    cfg = {"accounts": {"pathtoken": "acct-a"}, "path_tokens": True, "nodes": {}, "listen_port": port, "state_dir": str(tmp / "state"),
           "audit_log": str(tmp / "audit.jsonl"), "guide": str(tmp / "guide.md"), "repo_roots": [str(tmp / "repos")],
           "repo_user": os.environ.get("TEST_REPO_USER", ""),      # e.g. git: exercise the run-as-another-user path (root only)
           "oauth": {"issuer": base, "accounts": ["acct-a", "acct-b"], "password_file": str(tmp / "password.json"),
                     "ip_allow": "enforce", "prefix_url": (tmp / "prefixes.json").as_uri(), "access_ttl_s": 3600}}
    (tmp / "store" / "bucket").mkdir(parents=True)
    (tmp / "rclone.conf").write_text(f"[store]\ntype = alias\nremote = {tmp / 'store'}\nkey = secret\n")
    cfg["storage_configs"] = [str(tmp / "rclone.conf")]

    class Echo(http.server.BaseHTTPRequestHandler):       # stands in for the Hetzner and Cloudflare APIs
        def reply(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            seen = {"method": self.command, "path": self.path, "auth": self.headers.get("Authorization")}
            if self.headers.get("X-Auth-Key"):
                seen = {"key": f"{self.headers['X-Auth-Key']} {self.headers.get('X-Auth-Email')}"}
            body = json.dumps(seen).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        do_GET = do_POST = do_DELETE = reply

        def log_message(self, *a):
            pass

    echo = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Echo)
    threading.Thread(target=echo.serve_forever, daemon=True).start()
    (tmp / "secrets.env").write_text("HETZNER_API_TOKEN=hz-secret\nCF_API_TOKEN=cf-acct\nCF_ZONE_TOKEN=cf-zone\nCF_ACCOUNT_ID=acct9\n"
                                    "CF_GLOBAL_KEY=cf-global\nCF_AUTH_EMAIL=me@x\n")
    cfg.update(secrets_file=str(tmp / "secrets.env"), hetzner_api=f"http://127.0.0.1:{echo.server_port}",
               cloudflare_api=f"http://127.0.0.1:{echo.server_port}")
    (tmp / "config.json").write_text(json.dumps(cfg))
    if cfg["repo_user"]:
        tmp.chmod(0o755)
        sh("chown", "-R", cfg["repo_user"], str(tmp / "repos"))
    proc = subprocess.Popen([sys.executable, str(HERE / "gateway.py")], env={**os.environ, "ORCH_CONFIG": str(tmp / "config.json")})
    try:
        for _ in range(60):
            try:
                socket.create_connection(("127.0.0.1", port), 0.5).close()
                break
            except OSError:
                time.sleep(0.25)

        # ---- path-token route still works; repo tools
        s, _, r = mcp(base, "/k/pathtoken/mcp", "tools/list")
        names = {t["name"] for t in r["result"]["tools"]} if s == 200 else set()
        check("path token: tools listed", {"run", "guide", "repos", "repo_file", "repo_search", "repo_commit", "b2_remotes", "b2_list"} <= names, str(s))
        check("wrong path token: 404", mcp(base, "/k/nope/mcp", "tools/list")[0] == 404)
        k = "/k/pathtoken/mcp"
        r = tool(base, k, "repos", {})
        rows = r.get("result", [])
        check("repos lists the repository", any(x["repo"] == "own/demo" and x["default_branch"] == "main" for x in rows), str(r)[:200])
        check("repo_tree", "blob" in tool(base, k, "repo_tree", {"repo": "own/demo", "recursive": True}).get("text", ""))
        check("repo_file", "needle" in tool(base, k, "repo_file", {"repo": "own/demo", "path": "src/a.py"}).get("content", ""))
        r = tool(base, k, "repo_search", {"repo": "own/demo", "query": "NEEDLE"})
        check("repo_search", r.get("lines") == ["src/a.py:2:    return 'needle'"], str(r)[:200])
        check("repo_file outside the roots refused", "content" not in tool(base, k, "repo_file", {"repo": "../../etc", "path": "passwd"}))
        r = tool(base, k, "repo_commit", {"repo": "own/demo", "branch": "feature/x", "message": "add b",
                                          "files": {"src/b.py": "B = 1\n"}, "delete": ["src/a.py"]})
        check("repo_commit creates a branch", r.get("created_branch") is True and len(r.get("commit", "")) >= 40, str(r)[:300])
        check("repo_commit: new file on the branch", "B = 1" in tool(base, k, "repo_file", {"repo": "own/demo", "path": "src/b.py", "ref": "feature/x"}).get("content", ""))
        check("repo_commit: default branch untouched", "error" in tool(base, k, "repo_file", {"repo": "own/demo", "path": "src/b.py"}))
        check("repo_commit: path escape refused", "error" in tool(base, k, "repo_commit", {"repo": "own/demo", "branch": "feature/x", "message": "m", "files": {"../x": "1"}}))
        check("repo_commit: main takes reviewed merges only", "reviewed merges" in tool(base, k, "repo_commit", {"repo": "own/demo", "branch": "main", "message": "m", "files": {"z.txt": "1"}}).get("error", ""))
        check("repo_log", "add b" in tool(base, k, "repo_log", {"repo": "own/demo", "ref": "feature/x"}).get("text", ""))
        check("repo_show diff", "+B = 1" in tool(base, k, "repo_show", {"repo": "own/demo", "commit": "main..feature/x"}).get("text", ""))

        # ---- storage tools (an rclone alias remote onto a local folder stands in for B2)
        r = tool(base, k, "b2_remotes", {})
        r = r.get("result", [r])[0]
        check("b2_remotes", r.get("remote") == "store" and r.get("buckets") == ["bucket"] and "secret" not in json.dumps(r), str(r)[:200])
        check("b2_put", tool(base, k, "b2_put", {"remote": "store", "path": "bucket/dir/note.txt", "content": "hello b2"}).get("bytes") == 8)
        r = tool(base, k, "b2_list", {"remote": "store", "path": "bucket", "recursive": True})
        check("b2_list", any(e["path"] == "dir/note.txt" and e["size"] == 8 for e in r.get("entries", [])), str(r)[:200])
        check("b2_get", tool(base, k, "b2_get", {"remote": "store", "path": "bucket/dir/note.txt"}).get("content") == "hello b2")
        check("b2_get: unknown remote refused", "content" not in tool(base, k, "b2_get", {"remote": "nope", "path": "x"}))

        # ---- cloud tools against a local echo server: the token is added by the gateway and never returned
        r = tool(base, k, "hetzner", {"method": "GET", "path": "/servers", "query": {"page": 2}})
        check("hetzner: call passes with the token", r.get("json") == {"method": "GET", "path": "/servers?page=2", "auth": "Bearer hz-secret"}, str(r)[:200])
        check("hetzner: delete refused", "refused" in tool(base, k, "hetzner", {"method": "DELETE", "path": "/servers/1"}).get("error", ""))
        check("hetzner: rebuild refused", "refused" in tool(base, k, "hetzner", {"method": "POST", "path": "/servers/1/actions/rebuild"}).get("error", ""))
        r = tool(base, k, "cloudflare", {"method": "POST", "path": "/zones/z1/dns_records", "body": {"type": "A"}})
        check("cloudflare: account key for zone paths", r.get("json", {}).get("key") == "cf-global me@x", str(r)[:200])
        r = tool(base, k, "cloudflare", {"method": "GET", "path": "/zones/z1/settings", "token": "zone"})
        check("cloudflare: zone token on request", r.get("json", {}).get("auth") == "Bearer cf-zone", str(r)[:200])
        r = tool(base, k, "cloudflare", {"method": "GET", "path": "/accounts/{account_id}/workers/scripts"})
        check("cloudflare: account token and id", r.get("json") == {"method": "GET", "path": "/accounts/acct9/workers/scripts", "auth": "Bearer cf-acct"}, str(r)[:200])
        check("cloudflare: zone delete refused", "refused" in tool(base, k, "cloudflare", {"method": "DELETE", "path": "/zones/z1"}).get("error", ""))
        check("cloud: full address refused", "error" in tool(base, k, "hetzner", {"method": "GET", "path": "/x?y=1"}))

        # ---- OAuth discovery and the closed door
        s, h, _ = mcp(base, "/mcp", "tools/list")
        check("/mcp without a token: 401 + pointer to the metadata", s == 401 and "resource_metadata=" in h.get("WWW-Authenticate", ""), str(s))
        check("/mcp from an address outside the list: 403", mcp(base, "/mcp", "tools/list", ip=BAD_IP)[0] == 403)
        s, _, b = call(base, "/.well-known/oauth-protected-resource")
        check("resource metadata", s == 200 and json.loads(b)["authorization_servers"] == [base])
        s, _, b = call(base, "/.well-known/oauth-authorization-server")
        meta = json.loads(b)
        check("server metadata", meta["code_challenge_methods_supported"] == ["S256"] and meta["registration_endpoint"] == base + "/register")

        # ---- registration
        redirect = "https://chatgpt.com/connector_platform_oauth_redirect"
        check("register: foreign redirect refused", call(base, "/register", {"redirect_uris": ["https://evil.example/cb"]}, as_json=True)[0] == 400)
        check("register: http redirect refused", call(base, "/register", {"redirect_uris": ["http://chatgpt.com/cb"]}, as_json=True)[0] == 400)
        check("register: outside the address list refused", call(base, "/register", {"redirect_uris": [redirect]}, ip=BAD_IP, as_json=True)[0] == 403)
        s, _, b = call(base, "/register", {"redirect_uris": [redirect], "client_name": "ChatGPT <b>x</b>"}, as_json=True)
        cid = json.loads(b).get("client_id", "")
        check("register: client created", s == 201 and cid.startswith("c_"))

        # ---- sign-in
        verifier = secrets.token_urlsafe(40)
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
        q = {"response_type": "code", "client_id": cid, "redirect_uri": redirect, "state": "st1",
             "code_challenge": challenge, "code_challenge_method": "S256", "resource": base + "/mcp"}
        s, _, b = call(base, "/authorize?" + urlencode(q), ip=BAD_IP)
        check("authorize before a password is set: refused", s == 503)
        (tmp / "password.json").write_text(json.dumps(oauth.hash_password(password)))
        check("authorize: unknown client refused", call(base, "/authorize?" + urlencode({**q, "client_id": "c_x"}))[0] == 400)
        check("authorize: other redirect refused", call(base, "/authorize?" + urlencode({**q, "redirect_uri": "https://chatgpt.com/other"}))[0] == 400)
        s, h, _ = call(base, "/authorize?" + urlencode({**q, "code_challenge": ""}))
        check("authorize: PKCE required", s == 302 and "error=invalid_request" in h.get("Location", ""))
        s, h, b = call(base, "/authorize?" + urlencode(q), ip=BAD_IP)       # the owner's browser: any address
        req = (re.search(r'name="req" value="([^"]+)"', b) or [None, ""])[1]
        check("authorize: sign-in page", s == 200 and req and "&lt;b&gt;" in b and "<b>x</b>" not in b and h.get("X-Frame-Options") == "DENY")
        s, _, b = call(base, "/authorize", {"req": req, "password": "wrong", "account": "acct-b", "action": "approve"}, ip=BAD_IP)
        check("authorize: wrong password stays on the page", s == 200 and "Wrong password" in b)
        s, _, b = call(base, "/authorize", {"req": req, "password": password, "account": "root", "action": "approve"}, ip=BAD_IP)
        check("authorize: unknown account refused", s == 200 and "Choose which account" in b)
        s, h, _ = call(base, "/authorize", {"req": req, "password": password, "account": "acct-b", "action": "approve"}, ip=BAD_IP)
        loc = urlparse(h.get("Location", ""))
        back = parse_qs(loc.query)
        code = back.get("code", [""])[0]
        check("authorize: approved, back to ChatGPT with a code", s == 302 and loc.netloc == "chatgpt.com" and code and back.get("state") == ["st1"])
        check("authorize: request cannot be replayed", call(base, "/authorize", {"req": req, "password": password, "account": "acct-b", "action": "approve"})[0] == 400)

        # ---- tokens
        t = {"grant_type": "authorization_code", "code": code, "redirect_uri": redirect, "client_id": cid}
        check("token: outside the address list refused", call(base, "/token", {**t, "code_verifier": verifier}, ip=BAD_IP)[0] == 403)
        s, _, b = call(base, "/token", {**t, "code_verifier": verifier})
        tok = json.loads(b)
        check("token: issued", s == 200 and tok.get("token_type") == "Bearer" and tok.get("refresh_token"), b[:200])
        check("token: code is single use", call(base, "/token", {**t, "code_verifier": verifier})[0] == 400)
        access = tok.get("access_token", "")
        s, _, r = mcp(base, "/mcp", "tools/list", token=access)
        check("/mcp with the token: tools listed", s == 200 and len(r["result"]["tools"]) >= 16, str(s))
        check("/mcp with the token from another address: 403", mcp(base, "/mcp", "tools/list", token=access, ip=BAD_IP)[0] == 403)
        s, h, _ = mcp(base, "/mcp", "tools/list", token="x" + access)
        check("/mcp with a wrong token: 401 invalid_token", s == 401 and "invalid_token" in h.get("WWW-Authenticate", ""))
        check("tool call through OAuth", tool(base, "/mcp", "guide", {}, access).get("result") == "test guide")
        audit = (tmp / "audit.jsonl").read_text()
        check("audit names the OAuth account", '"account": "acct-b", "event": "guide"' in audit)
        check("audit holds no token or password", access not in audit and password not in audit and tok["refresh_token"] not in audit)
        store = (tmp / "state" / "oauth.json")
        check("token store holds only hashes, mode 600", access not in store.read_text() and (os.name == "nt" or store.stat().st_mode & 0o777 == 0o600))

        s, _, b = call(base, "/token", {"grant_type": "refresh_token", "refresh_token": tok["refresh_token"], "client_id": cid})
        tok2 = json.loads(b)
        check("refresh: new pair", s == 200 and tok2.get("access_token") not in ("", None, access))
        check("refresh: old refresh token is dead", call(base, "/token", {"grant_type": "refresh_token", "refresh_token": tok["refresh_token"], "client_id": cid})[0] == 400)
        check("refresh: a replayed token ends that sign-in", mcp(base, "/mcp", "tools/list", token=tok2["access_token"])[0] == 401)
        check("refresh: unknown client refused", call(base, "/token", {"grant_type": "refresh_token", "refresh_token": tok2["refresh_token"], "client_id": "c_x"})[0] == 401)
        check("revoke", call(base, "/revoke", {"token": tok2["access_token"], "client_id": cid})[0] == 200
              and mcp(base, "/mcp", "tools/list", token=tok2["access_token"])[0] == 401)

        # ---- a stolen code is useless without the verifier
        s, _, b = call(base, "/authorize?" + urlencode(q))
        req = re.search(r'name="req" value="([^"]+)"', b)[1]
        _, h, _ = call(base, "/authorize", {"req": req, "password": password, "account": "acct-a", "action": "approve"})
        code = parse_qs(urlparse(h["Location"]).query)["code"][0]
        check("token: wrong PKCE verifier refused", call(base, "/token", {**t, "code": code, "code_verifier": "x" * 43})[0] == 400)
        check("token: and the code is burnt", call(base, "/token", {**t, "code": code, "code_verifier": verifier})[0] == 400)
        s, _, b = call(base, "/authorize?" + urlencode(q))
        req = re.search(r'name="req" value="([^"]+)"', b)[1]
        s, h, _ = call(base, "/authorize", {"req": req, "action": "deny"})
        check("deny goes back with access_denied", s == 302 and "error=access_denied" in h.get("Location", ""))

        # ---- owner command: revoke-all is seen by the running gateway
        subprocess.run([sys.executable, str(HERE / "oauth.py"), "revoke-all"], env={**os.environ, "ORCH_CONFIG": str(tmp / "config.json")},
                       check=True, stdout=subprocess.DEVNULL)
        check("revoke-all closes live tokens without a restart", mcp(base, "/mcp", "tools/list", token=access)[0] == 401)

        # ---- wrong passwords are rate limited
        s, _, b = call(base, "/register", {"redirect_uris": [redirect]}, as_json=True)
        q["client_id"] = json.loads(b)["client_id"]
        _, _, b = call(base, "/authorize?" + urlencode(q))
        req = re.search(r'name="req" value="([^"]+)"', b)[1]
        codes = [call(base, "/authorize", {"req": req, "password": "bad", "account": "acct-a", "action": "approve"})[0] for _ in range(6)]
        check("lockout after repeated wrong passwords", codes[-1] == 429 and
              call(base, "/authorize", {"req": req, "password": password, "account": "acct-a", "action": "approve"})[0] == 429, str(codes))
    finally:
        proc.terminate()
        try:
            proc.wait(10)
        except subprocess.TimeoutExpired:
            proc.kill()
        import shutil
        shutil.rmtree(tmp, ignore_errors=True)
    print(f"\n{'ALL PASSED' if not fails else str(len(fails)) + ' FAILED: ' + '; '.join(fails)}")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
