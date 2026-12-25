#!/usr/bin/env python3
"""Fill a saved login into a browser tab on this machine. No model in here: the caller sends a reference, the
gateway sends the secret to the node agent, and this module puts it in the page. Standard library only.

The browser must offer the DevTools protocol on 127.0.0.1 (start it hidden, for example
    msedge --headless=new --remote-debugging-port=9222 --user-data-dir=<a profile kept for this>).

Safety:
- The fill runs in an isolated world made for the tab's top frame. The page's own scripts cannot change the
  built-ins the check uses, and a navigation between the check and the fill destroys that world, so the call fails
  instead of typing into another site.
- The address is checked twice: by the browser's frame tree and by location inside the isolated world. Both must
  be https and on one of the login's hosts (or a subdomain).
- Nothing is read back. The reply holds only which fields were filled.
Known limit: anything else that can reach the DevTools port on this machine can read the page, as can the site itself.
"""
import base64, json, os, re, socket, struct, urllib.request

USER_RE = r"user|email|e-mail|login|ident|account"
OTP_RE = r"otp|totp|2fa|mfa|one.?time|verif|passcode|auth.?code|security.?code"

FILL_JS = r"""
(function (a) {
  if (window.top !== window) return {error: "not the top frame"};
  if (location.protocol !== "https:") return {error: "refused: the page is not https"};
  var h = location.hostname.toLowerCase().replace(/\.$/, "");
  var ok = false;
  for (var i = 0; i < a.hosts.length; i++) {
    var x = a.hosts[i];
    if (x && (h === x || h.slice(-(x.length + 1)) === "." + x)) ok = true;
  }
  if (!ok) return {error: "refused: this login is not saved for " + h};
  function vis(e) { return !e.disabled && !e.readOnly && e.getClientRects().length > 0; }
  function all(sel) { return Array.prototype.filter.call(document.querySelectorAll(sel), vis); }
  function label(e) { return [e.name, e.id, e.getAttribute("autocomplete"), e.getAttribute("aria-label"), e.placeholder].join(" "); }
  var texty = 'input:not([type]),input[type=text],input[type=email],input[type=tel],input[type=number]';
  var pw = all("input[type=password]")[0] || null;
  var otpRe = new RegExp(a.otp_re, "i"), userRe = new RegExp(a.user_re, "i");
  var otp = all(texty + ",input[type=password]").filter(function (e) {
    return e !== pw && (e.getAttribute("autocomplete") === "one-time-code" || otpRe.test(label(e)));
  })[0] || null;
  var user = null, texts = all(texty).filter(function (e) { return e !== otp; });
  if (pw) {
    var scope = pw.form ? texts.filter(function (e) { return e.form === pw.form; }) : texts;
    for (var j = 0; j < scope.length; j++)
      if (scope[j].compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING) user = scope[j];
  } else {
    user = texts.filter(function (e) { return e.type === "email" || userRe.test(label(e)); })[0] || null;
  }
  var setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
  function put(e, v) {
    e.focus();
    setter.call(e, v);
    e.dispatchEvent(new Event("input", {bubbles: true}));
    e.dispatchEvent(new Event("change", {bubbles: true}));
  }
  var filled = [];
  if (user && a.username) { put(user, a.username); filled.push("username"); }
  if (pw && a.password) { put(pw, a.password); filled.push("password"); }
  if (otp && a.code) { put(otp, a.code); filled.push("code"); }
  if (!filled.length) return {error: "no matching login field is visible on the page", host: h};
  var submitted = false, last = (otp && a.code) ? otp : (pw && a.password) ? pw : user;
  if (a.submit && last.form) {
    if (last.form.requestSubmit) last.form.requestSubmit(); else last.form.submit();
    submitted = true;
  }
  return {filled: filled, submitted: submitted, host: h};
})
"""


def host_allowed(url: str, hosts) -> bool:
    """https only; the host is one of hosts or a subdomain of one. Same rule as vault.host_matches."""
    m = re.match(r"^https://([^/:?#@\\]+)(?::\d+)?(?:[/?#]|$)", (url or "").strip().lower())
    if not m:
        return False
    h = m.group(1).rstrip(".")
    return any(h == x or h.endswith("." + x) for x in (str(e).lower().strip(".") for e in hosts) if x)


class WS:
    """Just enough of a WebSocket client for DevTools on localhost: text frames, client masking, no extensions."""

    def __init__(self, url: str, timeout: float = 10):
        m = re.match(r"^ws://(127\.0\.0\.1|localhost|\[::1\]):(\d+)(/.*)$", url)
        if not m:
            raise ValueError("DevTools address is not on this machine")
        self.s = socket.create_connection((m.group(1).strip("[]"), int(m.group(2))), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        self.s.sendall((f"GET {m.group(3)} HTTP/1.1\r\nHost: {m.group(1)}:{m.group(2)}\r\nUpgrade: websocket\r\n"
                        f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        head = b""
        while b"\r\n\r\n" not in head:
            chunk = self.s.recv(1)
            if not chunk:
                raise ConnectionError("DevTools closed the connection")
            head += chunk
        if b" 101 " not in head.split(b"\r\n", 1)[0]:
            raise ConnectionError("DevTools refused the connection")
        self.n = 0

    def _read(self, n: int) -> bytes:
        buf = b""
        while len(buf) < n:
            chunk = self.s.recv(n - len(buf))
            if not chunk:
                raise ConnectionError("DevTools closed the connection")
            buf += chunk
        return buf

    def send(self, text: str):
        data, mask = text.encode(), os.urandom(4)
        n = len(data)
        head = bytes([0x81]) + (bytes([0x80 | n]) if n < 126 else bytes([0xFE]) + struct.pack(">H", n) if n < 65536
                                else bytes([0xFF]) + struct.pack(">Q", n))
        self.s.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))

    def recv(self) -> str:
        out = b""
        while True:
            b0, b1 = self._read(2)
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack(">H", self._read(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", self._read(8))[0]
            mask = self._read(4) if b1 & 0x80 else b""
            data = self._read(n)
            if mask:
                data = bytes(b ^ mask[i % 4] for i, b in enumerate(data))
            op = b0 & 0x0F
            if op == 8:
                raise ConnectionError("DevTools closed the connection")
            if op in (0, 1, 2):
                out += data
                if b0 & 0x80:
                    return out.decode("utf-8", "replace")

    def call(self, method: str, **params) -> dict:
        self.n += 1
        self.send(json.dumps({"id": self.n, "method": method, "params": params}))
        while True:
            msg = json.loads(self.recv())
            if msg.get("id") == self.n:
                if "error" in msg:
                    raise RuntimeError(f"{method}: {msg['error'].get('message', 'failed')}")
                return msg.get("result", {})

    def close(self):
        try:
            self.s.close()
        except OSError:
            pass


def targets(port: int) -> list:
    req = urllib.request.Request(f"http://127.0.0.1:{int(port)}/json/list")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))       # never through a proxy
    with opener.open(req, timeout=5) as r:
        return [t for t in json.loads(r.read()) if t.get("type") == "page"]


def fill(port: int, hosts, fields: dict, tab: str = "", submit: bool = True) -> dict:
    """Fill fields (username, password, code) into one tab. Returns {"filled": [...], "submitted": bool, "host": …}
    or {"error": …}. Never returns or logs a field value."""
    hosts = [str(h).lower().strip(".") for h in hosts if h]
    if not hosts:
        return {"error": "refused: the login has no hosts saved, so there is nothing to check the page against"}
    try:
        pages = targets(port)
    except Exception:
        return {"error": f"no browser with DevTools is listening on 127.0.0.1:{int(port)} on this node"}
    if tab:
        pages = [t for t in pages if t.get("id") == tab]
    else:
        pages = [t for t in pages if host_allowed(t.get("url", ""), hosts)]
    if len(pages) != 1:
        return {"error": ("no open tab matches" if not pages else "more than one tab matches: give tab"),
                "tabs": [{"tab": t.get("id"), "host": re.sub(r"^\w+://([^/?#]*).*$", r"\1", t.get("url", ""))[:80]}
                         for t in (pages or targets(port))][:20]}
    ws = WS(pages[0]["webSocketDebuggerUrl"])
    try:
        frame = ws.call("Page.getFrameTree")["frameTree"]["frame"]
        if not host_allowed(frame.get("url", ""), hosts):
            return {"error": "refused: the tab is not on an https page of this login's hosts"}
        ctx = ws.call("Page.createIsolatedWorld", frameId=frame["id"], worldName="orch-fill")["executionContextId"]
        arg = {"hosts": hosts, "submit": bool(submit), "user_re": USER_RE, "otp_re": OTP_RE,
               **{k: str(fields.get(k) or "") for k in ("username", "password", "code")}}
        res = ws.call("Runtime.evaluate", contextId=ctx, returnByValue=True,
                      expression=f"{FILL_JS.strip()}({json.dumps(arg)})")
        if res.get("exceptionDetails"):
            return {"error": "the page changed during the fill and it did not finish; look at the page, then try again"}
        out = res.get("result", {}).get("value")
        return out if isinstance(out, dict) else {"error": "the fill gave no answer"}
    except (ConnectionError, RuntimeError, OSError, KeyError) as e:
        return {"error": f"fill failed: {type(e).__name__}"}
    finally:
        ws.close()
