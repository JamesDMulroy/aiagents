"""Tests for cdp_fill.py against a real headless browser and a local https site.
Run: python -m pytest test_cdp_fill.py -q      (skipped when no Edge or Chrome is installed)
The browser is headless (no window), uses a throwaway profile and is stopped by its own PID."""
import datetime, http.server, json, os, shutil, socket, ssl, subprocess, sys, threading, time, urllib.parse, urllib.request
from pathlib import Path
import pytest
sys.path.insert(0, str(Path(__file__).parent))
import cdp_fill

PW = "Fill-Secret-Value-9"
LOGIN = """<form method=post action=/submit><input name=q type=hidden value=1>
<input name=email type=email><input name=pass type=password><button>Go</button></form>
<script>window.seen=[];document.querySelector('[name=pass]').addEventListener('input',function(){seen.push('input')});</script>"""
EVIL = """<script>Array.prototype.some=function(){return true};Array.prototype.filter=function(){return this};
String.prototype.slice=function(){return "."+"example.test"};String.prototype.endsWith=function(){return true};
Object.defineProperty(window,'top',{get:function(){return window}});</script>""" + LOGIN
PAGES = {"/login": LOGIN, "/evil": EVIL,
         "/otp": "<form method=post action=/submit><input name=code autocomplete=one-time-code></form>",
         "/userstep": "<form method=post action=/submit><input name=username type=text></form>",
         "/none": "<p>nothing here</p>", "/submit": "ok"}
POSTS = []


class Handler(http.server.BaseHTTPRequestHandler):
    def _send(self):
        body = PAGES.get(self.path.split("?")[0], "").encode()
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    do_GET = _send

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        POSTS.append((self.headers.get("Host", ""), urllib.parse.parse_qs(data)))
        self._send()

    def log_message(self, *a):
        pass


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def make_cert(d: Path):
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import ec
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "example.test")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name).public_key(key.public_key())
            .serial_number(x509.random_serial_number()).not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=2)).sign(key, hashes.SHA256()))
    (d / "c.pem").write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    (d / "k.pem").write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                                serialization.NoEncryption()))
    return d / "c.pem", d / "k.pem"


def find_browser():
    for p in (os.environ.get("ORCH_TEST_BROWSER"), r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
              r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
              r"C:\Program Files\Google\Chrome\Application\chrome.exe", shutil.which("chromium"),
              shutil.which("google-chrome")):
        if p and Path(p).exists():
            return p


@pytest.fixture(scope="module")
def site(tmp_path_factory):
    exe = find_browser()
    if not exe:
        pytest.skip("no Edge or Chrome on this machine")
    d = tmp_path_factory.mktemp("fill")
    cert, key = make_cert(d)
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(cert, key)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    web, dev = srv.server_address[1], free_port()
    proc = subprocess.Popen(
        [exe, "--headless=new", f"--remote-debugging-port={dev}", f"--user-data-dir={d / 'profile'}",
         "--ignore-certificate-errors", "--host-resolver-rules=MAP * 127.0.0.1", "--no-first-run",
         "--disable-gpu", "about:blank"],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
    try:
        for _ in range(60):
            try:
                cdp_fill.targets(dev)
                break
            except Exception:
                time.sleep(0.5)
        else:
            pytest.skip("the browser did not open its DevTools port")
        yield {"web": web, "dev": dev}
    finally:
        if os.name == "nt":      # this test's own browser, by the PID recorded at launch, with its children
            subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], capture_output=True,
                           creationflags=subprocess.CREATE_NO_WINDOW)
        else:
            proc.kill()
        proc.wait(15)
        srv.shutdown()


def open_tab(site, host, path):
    url = f"https://{host}:{site['web']}{path}"
    req = urllib.request.Request(f"http://127.0.0.1:{site['dev']}/json/new?{urllib.parse.quote(url, safe='')}", method="PUT")
    tab = json.loads(urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=10).read())
    for _ in range(40):
        if page_eval(tab, "document.readyState") == "complete" and page_eval(tab, "location.pathname") == path:
            return tab
        time.sleep(0.25)
    raise AssertionError("page did not load")


def page_eval(tab, expr):
    ws = cdp_fill.WS(tab["webSocketDebuggerUrl"])
    try:
        return ws.call("Runtime.evaluate", expression=expr, returnByValue=True).get("result", {}).get("value")
    finally:
        ws.close()


FIELDS = {"username": "alex@example.test", "password": PW, "code": "123456"}


def test_host_allowed():
    ok = cdp_fill.host_allowed
    assert ok("https://example.test/login", ["example.test"]) and ok("https://a.example.test:8443/x", ["Example.test."])
    for bad in ("http://example.test/", "https://notexample.test/", "https://example.test.evil.io/",
                "https://evil.io/?https://example.test/", "https://example.test@evil.io/", "https://evil.io\\@example.test/",
                "about:blank", "", "file:///c:/x"):
        assert not ok(bad, ["example.test"]), bad
    assert not ok("https://example.test/", []) and not ok("https://example.test/", [""])


def test_fills_and_submits(site):
    POSTS.clear()
    tab = open_tab(site, "login.example.test", "/login")
    r = cdp_fill.fill(site["dev"], ["example.test"], FIELDS, tab["id"])
    assert r == {"filled": ["username", "password"], "submitted": True, "host": "login.example.test"}
    assert PW not in json.dumps(r)
    for _ in range(40):
        if POSTS:
            break
        time.sleep(0.25)
    assert POSTS[0][1]["email"] == ["alex@example.test"] and POSTS[0][1]["pass"] == [PW]


def test_no_submit_fires_input_event_and_finds_tab_by_host(site):
    POSTS.clear()
    tab = open_tab(site, "app.example.test", "/login")
    for t in cdp_fill.targets(site["dev"]):                     # leave only this tab on the site
        if t["id"] != tab["id"] and "example.test" in t["url"]:
            urllib.request.build_opener(urllib.request.ProxyHandler({})).open(
                f"http://127.0.0.1:{site['dev']}/json/close/{t['id']}", timeout=5).read()
    for _ in range(40):                                         # closing a tab takes a moment
        if sum("example.test" in t["url"] for t in cdp_fill.targets(site["dev"])) == 1:
            break
        time.sleep(0.25)
    r = cdp_fill.fill(site["dev"], ["example.test"], FIELDS, "", submit=False)
    assert r.get("filled") == ["username", "password"] and r["submitted"] is False, r
    assert page_eval(tab, "seen.join()") == "input"
    assert page_eval(tab, "document.querySelector('[name=pass]').value.length") == len(PW)
    assert POSTS == []


def test_refuses_other_site_even_when_the_page_fakes_builtins(site):
    POSTS.clear()
    tab = open_tab(site, "evil.test", "/evil")
    r = cdp_fill.fill(site["dev"], ["example.test"], FIELDS, tab["id"])
    assert "refused" in r["error"] and "filled" not in r
    assert page_eval(tab, "document.querySelector('[name=pass]').value") == ""
    assert page_eval(tab, "document.querySelector('[name=email]').value") == ""
    assert POSTS == []


def test_isolated_world_check_holds_on_its_own(site):
    """The second check (inside the page's isolated world) refuses by itself, with the page's built-ins poisoned."""
    tab = open_tab(site, "evil.test", "/evil")
    ws = cdp_fill.WS(tab["webSocketDebuggerUrl"])
    try:
        frame = ws.call("Page.getFrameTree")["frameTree"]["frame"]
        ctx = ws.call("Page.createIsolatedWorld", frameId=frame["id"], worldName="t")["executionContextId"]
        arg = {"hosts": ["example.test"], "submit": True, "user_re": cdp_fill.USER_RE, "otp_re": cdp_fill.OTP_RE, **FIELDS}
        out = ws.call("Runtime.evaluate", contextId=ctx, returnByValue=True,
                      expression=f"{cdp_fill.FILL_JS.strip()}({json.dumps(arg)})")["result"]["value"]
    finally:
        ws.close()
    assert "refused" in out["error"]
    assert page_eval(tab, "document.querySelector('[name=pass]').value") == ""


def test_one_time_code_and_username_only_steps(site):
    POSTS.clear()
    tab = open_tab(site, "login.example.test", "/otp")
    assert cdp_fill.fill(site["dev"], ["example.test"], FIELDS, tab["id"])["filled"] == ["code"]
    tab = open_tab(site, "login.example.test", "/userstep")
    assert cdp_fill.fill(site["dev"], ["example.test"], FIELDS, tab["id"], submit=False)["filled"] == ["username"]
    for _ in range(40):
        if POSTS:
            break
        time.sleep(0.25)
    assert POSTS[0][1] == {"code": ["123456"]}


def test_errors_never_carry_the_secret(site):
    tab = open_tab(site, "login.example.test", "/none")
    outs = [cdp_fill.fill(site["dev"], ["example.test"], FIELDS, tab["id"]),
            cdp_fill.fill(site["dev"], ["example.test"], FIELDS, "no-such-tab"),
            cdp_fill.fill(site["dev"], [], FIELDS, tab["id"]),
            cdp_fill.fill(free_port(), ["example.test"], FIELDS, "")]
    assert all("error" in o for o in outs)
    assert PW not in json.dumps(outs) and "123456" not in json.dumps(outs)
