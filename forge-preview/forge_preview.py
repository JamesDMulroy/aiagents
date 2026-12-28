#!/usr/bin/env python3
"""forge-preview: see any branch or pull request of a Forgejo repo as a live site, on the git itself.

  /<owner>/<repo>/preview/<branch|pull/N|sha>/<path>   the site at that commit, beside the repo
  /-/preview/                                          every site you can see, with its branches
  /-/preview/has?path=<forge page>                     JSON for the forge's "Preview" button

Access is the forge's own: a page load sends the visitor's Forgejo cookie to Forgejo and gets the
repos they can read. Previews are served with a CSP sandbox, so the site's code runs in an opaque
origin and never sees the forge session; its own requests carry the gateway's fp_sid cookie.

The site is read straight from the bare repo (git archive of the site folder at that commit) into
a cache keyed by commit. The site folder is .forgejo/preview.json {"root": ...} or the first of
site/ public/ dist/ build/ docs/ _site/ ./ that has index.html. Root links ("/x") are rewritten
under the preview prefix. Everything a preview shows comes from the repo: a missing file is 404.
"""
import hashlib
import html
import json
import mimetypes
import os
import re
import secrets
import shutil
import subprocess
import sys
import tarfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CFG = {
    "git_host": os.environ.get("FP_GIT_HOST", "localhost"),
    "forge_cookie": os.environ.get("FP_FORGE_COOKIE", "i_like_gitea"),  # Forgejo [session] COOKIE_NAME
    "forge": os.environ.get("FP_FORGE", "http://127.0.0.1:3100"),
    "repos": os.environ.get("FP_REPOS", "/srv/forge-repos"),
    "cache": os.environ.get("FP_CACHE", "/var/cache/forge-preview"),
    "listen": os.environ.get("FP_LISTEN", "127.0.0.1:3110"),
    "keep": int(os.environ.get("FP_KEEP", "6")),  # cached commits kept per repo
}
SESSION_TTL, ACCESS_TTL = 3600, 60
SITE_DIRS = ["site", "public", "dist", "build", "docs", "_site", ""]
NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}$")
HEX = re.compile(r"^[0-9a-f]{7,40}$")

SESSIONS, ACCESS = {}, {}
_REFS, _SITES = {}, {}
_LOCK = threading.Lock()
_EXTRACT_LOCKS = {}


# ---------- forge (Forgejo web routes with the visitor's own cookie) ----------
# Forgejo 15 refuses browser sessions on /api/v1, so this uses the web routes the
# forge's own pages call. A redirect means "not signed in" and is never followed.

class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *a, **k):
        return None


_OPENER = urllib.request.build_opener(_NoRedirect)


def forge_get(path, cookie):
    """(status, parsed JSON or None, text) for a forge web path, redirects not followed."""
    r = urllib.request.Request(CFG["forge"] + path, headers={"Cookie": cookie, "Accept": "application/json"})
    try:
        with _OPENER.open(r, timeout=15) as resp:
            status, text = resp.status, resp.read(4 << 20).decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, None, ""
    except OSError:
        return 502, None, ""
    try:
        return status, json.loads(text), text
    except ValueError:
        return status, None, text


def search_repos(cookie, q=""):
    """Lower-case full names of every repo the visitor can read (matching q)."""
    names = set()
    for n in range(1, 41):
        st, data, _ = forge_get(f"/repo/search?limit=50&page={n}&q={urllib.parse.quote(q)}", cookie)
        items = (data or {}).get("data") or [] if st == 200 and isinstance(data, dict) else []
        for x in items:
            repo = x.get("repository", x) if isinstance(x, dict) else {}
            names.add(str(repo.get("full_name", "")).lower())
        if len(items) < 50:
            break
    names.discard("")
    return names


def signed_in_user(cookie):
    """The visitor's login name, '' if signed in but unnamed, None if not signed in."""
    if not cookie:
        return None
    st, _, text = forge_get("/user/settings", cookie)
    if st != 200:
        return None
    m = re.search(r'name="name"[^>]*\bvalue="([^"]+)"', text)
    return html.unescape(m.group(1)) if m else ""


def can_read(cookie, owner, repo):
    if not cookie:
        return False
    key = (hashlib.sha256(cookie.encode()).hexdigest(), owner.lower(), repo.lower())
    hit = ACCESS.get(key)
    if hit and hit[1] > time.time():
        return hit[0]
    ok = f"{owner}/{repo}".lower() in search_repos(cookie, repo)
    ACCESS[key] = (ok, time.time() + ACCESS_TTL)
    return ok


# ---------- git ----------

def git(rd, *args, timeout=30):
    p = subprocess.run(["git", "-c", f"safe.directory={rd}", "--git-dir", rd, *args],
                       capture_output=True, timeout=timeout)
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None


def repo_dir(owner, repo):
    if not (NAME.match(owner) and NAME.match(repo)):
        return None
    rd = os.path.join(CFG["repos"], owner.lower(), repo.lower() + ".git")
    return rd if os.path.isdir(rd) else None


def refs(rd):
    """{name: (sha, unix time)} for branches and pull/N; cached a few seconds."""
    hit = _REFS.get(rd)
    if hit and hit[1] > time.time():
        return hit[0]
    out = git(rd, "for-each-ref", "--format=%(refname)%00%(objectname)%00%(committerdate:unix)",
              "refs/heads", "refs/pull") or ""
    found = {}
    for line in out.splitlines():
        name, sha, when = (line.split("\0") + ["", ""])[:3]
        if name.startswith("refs/heads/"):
            found[name[11:]] = (sha, int(when or 0))
        elif name.startswith("refs/pull/") and name.endswith("/head"):
            found["pull/" + name[10:-5]] = (sha, int(when or 0))
    _REFS[rd] = (found, time.time() + 5)
    return found


def default_branch(rd):
    head = (git(rd, "symbolic-ref", "HEAD") or "").strip()
    return head[11:] if head.startswith("refs/heads/") else None


def resolve(rd, parts):
    """Longest branch (or pull/N, or commit) prefix of parts -> (ref, sha, rest) or None."""
    found = refs(rd)
    for i in range(len(parts), 0, -1):
        name = "/".join(parts[:i])
        if name in found:
            return name, found[name][0], parts[i:]
    if parts and HEX.match(parts[0]):
        sha = (git(rd, "rev-parse", "--verify", "-q", parts[0] + "^{commit}") or "").strip()
        if sha:
            return parts[0], sha, parts[1:]
    return None


def clean_root(value):
    if not isinstance(value, str):
        return None
    value = value.strip().strip("/")
    if value in ("", "."):
        return ""
    bits = value.split("/")
    if value.startswith("\\") or any(b in ("", ".", "..") or "\\" in b for b in bits):
        return None
    return value


def site_config(rd, sha):
    """{"root"} for the site at sha, or None when the commit has no site."""
    key = (rd, sha)
    if key in _SITES:
        return _SITES[key]
    conf = {}
    raw = git(rd, "show", f"{sha}:.forgejo/preview.json")
    if raw:
        try:
            conf = json.loads(raw)
        except ValueError:
            conf = {}
        conf = conf if isinstance(conf, dict) else {}
    root = clean_root(conf.get("root")) if "root" in conf else None
    if root is None:
        listed = set((git(rd, "ls-tree", "--name-only", sha, "--",
                          *[f"{d}/index.html" if d else "index.html" for d in SITE_DIRS]) or "").split("\n"))
        root = next((d for d in SITE_DIRS if (f"{d}/index.html" if d else "index.html") in listed), None)
    elif root and git(rd, "rev-parse", "--verify", "-q", f"{sha}:{root}") is None:
        root = None
    result = None if root is None else {"root": root}
    _SITES[key] = result
    return result


def extract(owner, repo, rd, sha, root):
    """The site folder at sha, unpacked once into the cache. Returns its directory."""
    base = os.path.join(CFG["cache"], owner.lower(), repo.lower())
    dest = os.path.join(base, sha)
    if os.path.isdir(dest):
        return dest
    with _LOCK:
        lock = _EXTRACT_LOCKS.setdefault(dest, threading.Lock())
    with lock:
        if os.path.isdir(dest):
            return dest
        os.makedirs(base, exist_ok=True)
        tmp = f"{dest}.tmp-{secrets.token_hex(4)}"
        os.makedirs(tmp)
        tree = f"{sha}:{root}" if root else sha
        proc = subprocess.Popen(["git", "-c", f"safe.directory={rd}", "--git-dir", rd, "archive", "--format=tar", tree],
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        try:
            with tarfile.open(fileobj=proc.stdout, mode="r|") as tar:
                tar.extractall(tmp, filter="data")
        finally:
            proc.stdout.close()
            proc.wait(timeout=120)
        if proc.returncode != 0:
            shutil.rmtree(tmp, ignore_errors=True)
            raise RuntimeError("git archive failed")
        os.replace(tmp, dest)
        prune(base)
    return dest


def prune(base):
    kids = [os.path.join(base, k) for k in os.listdir(base)]
    kids = sorted((k for k in kids if os.path.isdir(k)), key=os.path.getmtime, reverse=True)
    for old in kids[CFG["keep"]:]:
        shutil.rmtree(old, ignore_errors=True)


def safe_file(base, parts):
    """The file a request path maps to inside base (dir -> index.html, x -> x.html), or None."""
    root = os.path.realpath(base)
    path = os.path.realpath(os.path.join(root, *parts)) if parts else root
    if path != root and not path.startswith(root + os.sep):
        return None
    for cand in (path, os.path.join(path, "index.html"), path + ".html"):
        cand = os.path.realpath(cand)
        if (cand == root or cand.startswith(root + os.sep)) and os.path.isfile(cand):
            return cand
    return None


# ---------- rewriting ----------

_ATTR = re.compile(r"""(\s(?:href|src|action|poster|formaction|data-src)\s*=\s*)(["']?)/(?![/\\])""", re.I)
_SRCSET = re.compile(r"""(\ssrcset\s*=\s*)(?:(")([^"]*)"|(')([^']*)')""", re.I)
_CSSURL = re.compile(r"""(url\(\s*["']?)/(?![/\\])""", re.I)
_IMPORT = re.compile(r"""(@import\s+["'])/(?![/\\])""", re.I)


def rewrite_css(text, prefix):
    text = _CSSURL.sub(lambda m: m.group(1) + prefix + "/", text)
    return _IMPORT.sub(lambda m: m.group(1) + prefix + "/", text)


def rewrite_html(text, prefix):
    text = _ATTR.sub(lambda m: m.group(1) + m.group(2) + prefix + "/", text)

    def srcset(m):
        items = []
        quote = m.group(2) or m.group(4)
        value = m.group(3) if m.group(2) else m.group(5)
        for item in value.split(","):
            lead = item[:len(item) - len(item.lstrip())]
            body = item.lstrip()
            if body.startswith("/") and not body.startswith("//"):
                body = prefix + body
            items.append(lead + body)
        return m.group(1) + quote + ",".join(items) + quote

    return rewrite_css(_SRCSET.sub(srcset, text), prefix)


def banner(owner, repo, ref, sha):
    e = html.escape
    link = "color:#9cd2ff;text-decoration:underline;display:inline-flex;align-items:center;min-height:max(44px,2.2em)"
    return (
        '<div id="__forge_preview" style="position:fixed;left:12px;bottom:12px;z-index:2147483647;'
        "display:flex;gap:10px;align-items:center;flex-wrap:wrap;max-width:calc(100vw - 24px);"
        "box-sizing:border-box;padding:0 4px 0 14px;border-radius:10px;background:rgba(17,17,17,.92);"
        "color:#fff;font:clamp(14px,0.4vw + 10px,28px)/1.3 system-ui,-apple-system,Segoe UI,sans-serif;"
        'box-shadow:0 2px 10px rgba(0,0,0,.35)">'
        f"<span>Preview of <b>{e(ref)}</b> &middot; {e(sha[:8])}</span>"
        f'<a style="{link}" href="/{e(owner)}/{e(repo)}/commit/{e(sha)}">'
        f"{e(owner)}/{e(repo)}</a>"
        f'<a style="{link}" href="/-/preview/">All previews</a>'
        '<button type="button" aria-label="Hide preview bar" onclick="this.parentNode.remove()" '
        'style="min-width:max(44px,2.2em);min-height:max(44px,2.2em);border:0;background:none;color:#fff;font-size:1.4em;'
        'cursor:pointer">&times;</button></div>'
    )


def inject(text, snippet):
    at = text.lower().rfind("</body>")
    return text[:at] + snippet + text[at:] if at >= 0 else text + snippet


# ---------- small helpers ----------

def clean_next(value):
    if not value or not value.startswith("/") or value.startswith("//") or "\\" in value:
        return "/"
    return value


def page(title, body):
    return ("<!DOCTYPE html><html lang=en><head><meta charset=utf-8>"
            '<meta name=viewport content="width=device-width,initial-scale=1">'
            f"<meta name=robots content=noindex><title>{html.escape(title)}</title><style>"
            "html{font-size:clamp(15px,0.45vw + 12px,30px)}"
            "body{margin:0;font:1rem/1.5 system-ui,-apple-system,Segoe UI,sans-serif;"
            "color:#1b1b1b;background:#f6f7f9}main{box-sizing:border-box;width:100%;margin:0 auto;"
            "padding:clamp(16px,3vw,64px)}h1{font-size:1.6em;margin:0 0 .8em}"
            ".grid{display:grid;gap:1em;grid-template-columns:repeat(auto-fill,minmax(min(100%,22em),1fr))}"
            ".card{background:#fff;border:1px solid #e1e4e8;border-radius:12px;padding:1em 1.2em}"
            ".card h2{font-size:1.1em;margin:0 0 .4em;overflow-wrap:anywhere}"
            "a{color:#0a58ca}.card a.b{display:flex;align-items:center;min-height:max(44px,2.2em);overflow-wrap:anywhere}"
            ".muted{color:#666;font-size:.9em}code{background:#eef;padding:0 .3em;border-radius:4px}"
            f"</style></head><body><main>{body}</main></body></html>")


def preview_prefix(owner, repo, ref):
    return "/" + "/".join(urllib.parse.quote(p) for p in [owner, repo, "preview", *ref.split("/")])


def parse_cookie(header, name):
    for part in (header or "").split(";"):
        k, _, v = part.strip().partition("=")
        if k == name:
            return v
    return None


def purge():
    now = time.time()
    for store in (SESSIONS, ACCESS):
        for k in [k for k, v in list(store.items()) if (v["exp"] if isinstance(v, dict) else v[1]) < now]:
            store.pop(k, None)


# ---------- HTTP ----------

SANDBOX = "sandbox allow-scripts allow-forms allow-popups"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "forge-preview"

    def log_message(self, fmt, *args):  # path only, never query strings
        sys.stderr.write(f"{self.command} {self.path.split('?')[0]}\n")

    def do_HEAD(self):
        self.route(head=True)

    def do_GET(self):
        self.route(head=False)

    def send(self, status, body=b"", ctype="text/html; charset=utf-8", headers=None):
        if isinstance(body, str):
            body = body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Robots-Tag", "noindex, nofollow")
        self.send_header("X-Content-Type-Options", "nosniff")
        # Every answer depends on who is asking: no shared cache (Cloudflare caches
        # .png/.js URLs by default, even 404s and redirects) may keep one.
        headers = {"Cache-Control": "private, no-store", **self.extra, **(headers or {})}
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        if not self.head:
            self.wfile.write(body)

    def redirect(self, url, headers=None):
        self.send(302, b"", headers={"Location": url, **(headers or {})})

    def route(self, head):
        self.head, self.extra = head, {}
        try:
            host = (self.headers.get("Host") or "").split(":")[0].lower()
            url = urllib.parse.urlsplit(self.path)
            self.query = urllib.parse.parse_qs(url.query)
            decoded = urllib.parse.unquote(url.path)
            parts = [p for p in decoded.split("/") if p]
            if "\0" in decoded or any(p in (".", "..") for p in parts):
                return self.send(400, page("Bad request", "<h1>Bad request</h1>"))
            self.cookie = self.headers.get("Cookie") or ""
            if host != CFG["git_host"]:
                return self.send(404, page("Not found", "<h1>Not found</h1>"))
            if parts[:2] == ["-", "preview"]:
                return self.forge_side(parts[2:], decoded.endswith("/"))
            if len(parts) >= 3 and parts[2] == "preview":
                return self.preview(parts[0], parts[1], parts[3:], decoded.endswith("/"))
            return self.send(404, page("Not found", "<h1>Not found</h1>"))
        except Exception as e:  # keep serving; report the error class only
            sys.stderr.write(f"error: {type(e).__name__}: {e}\n")
            return self.send(500, page("Error", "<h1>Preview error</h1><p>Try again in a moment.</p>"))

    def q(self, name):
        return (self.query.get(name) or [""])[0]

    # --- who is asking ---
    def is_page_load(self):
        """A top-level page load: the only request that carries the forge's own (SameSite=Lax) cookie."""
        return (self.headers.get("Sec-Fetch-Dest") or "document") == "document"

    def session(self):
        """The visitor's preview session or None.

        Preview pages are sandboxed, so their requests never carry the forge cookie: they use
        fp_sid (SameSite=None). Page loads do carry it, and re-check the forge login with it
        at least every ACCESS_TTL seconds, so signing out of the forge ends previews too."""
        now = time.time()
        sid = parse_cookie(self.cookie, "fp_sid") or ""
        sess = SESSIONS.get(sid)
        if sess and sess["exp"] < now:
            SESSIONS.pop(sid, None)
            sess = None
        if not self.is_page_load():
            return sess
        forge = hashlib.sha256((parse_cookie(self.cookie, CFG["forge_cookie"]) or "").encode()).hexdigest()
        if sess and sess["forge"] == forge and now - sess["checked"] < ACCESS_TTL:
            return sess
        user = signed_in_user(self.cookie)
        if user is None:
            SESSIONS.pop(sid, None)
            return None
        if not sess or sess["forge"] != forge:  # first visit, or a different forge login
            purge()
            SESSIONS.pop(sid, None)
            sid, sess = secrets.token_urlsafe(32), {}
            SESSIONS[sid] = sess
            self.extra["Set-Cookie"] = f"fp_sid={sid}; Path=/; Secure; HttpOnly; SameSite=None"
        sess.update(user=user, repos=search_repos(self.cookie), forge=forge, checked=now, exp=now + SESSION_TTL)
        return sess

    def login(self):
        if not self.is_page_load():
            return self.send(404, page("Not found", "<h1>Not found</h1>"))
        return self.redirect("/user/login?redirect_to=" + urllib.parse.quote(clean_next(self.path), safe=""))

    # --- /-/preview/: the list of sites, and the forge button ---
    def forge_side(self, rest, slash):
        if rest == ["has"]:
            return self.has()
        if rest:
            return self.send(404, page("Not found", "<h1>Not found</h1>"))
        if not slash:
            return self.redirect("/-/preview/")
        sess = self.session()
        return self.index(sess) if sess else self.login()

    def has(self):
        """Which preview the forge page at ?path= should offer, if any."""
        none = json.dumps({"url": None})
        bits = [p for p in self.q("path").split("/") if p]
        if len(bits) < 2 or not can_read(self.cookie, bits[0], bits[1]):
            return self.send(200, none, "application/json")
        owner, repo, tail = bits[0], bits[1], bits[2:]
        rd = repo_dir(owner, repo)
        hit = None
        if rd:
            if tail[:2] in (["src", "branch"], ["commits", "branch"], ["src", "commit"]):
                hit = resolve(rd, tail[2:])
            elif tail[:1] == ["commit"] and len(tail) > 1:
                hit = resolve(rd, tail[1:2])
            elif tail[:1] == ["pulls"] and len(tail) > 1 and tail[1].isdigit():
                hit = resolve(rd, ["pull", tail[1]])
            elif not tail or tail[:1] in (["src"], ["commits"]):
                branch = default_branch(rd)
                hit = resolve(rd, [branch]) if branch else None
        body = none
        if hit and site_config(rd, hit[1]):
            body = json.dumps({"url": preview_prefix(owner, repo, hit[0]) + "/", "ref": hit[0]})
        return self.send(200, body, "application/json")

    # --- /<owner>/<repo>/preview/<branch|pull/N|sha>/<path> ---
    def preview(self, owner, repo, parts, slash):
        sess = self.session()
        if not sess:
            return self.login()
        rd = repo_dir(owner, repo)
        if not rd or f"{owner}/{repo}".lower() not in sess["repos"]:
            return self.not_found()
        if not parts:
            branch = default_branch(rd)
            return self.redirect(preview_prefix(owner, repo, branch) + "/") if branch else self.not_found()
        hit = resolve(rd, parts)
        if not hit:
            return self.not_found("That branch or commit does not exist.")
        ref, sha, rest = hit
        conf = site_config(rd, sha)
        if not conf:
            return self.not_found(
                f"<b>{html.escape(ref)}</b> has no site. Put an <code>index.html</code> in "
                "<code>site/</code>, <code>public/</code>, <code>dist/</code> or <code>docs/</code>, or add "
                '<code>.forgejo/preview.json</code> with <code>{"root": "folder"}</code>.')
        prefix = preview_prefix(owner, repo, ref)
        if not rest and not slash:
            return self.redirect(prefix + "/")
        base = extract(owner, repo, rd, sha, conf["root"])
        path = safe_file(base, rest)
        if not path:
            return self.not_found(f"<code>/{html.escape('/'.join(rest))}</code> is not in {html.escape(ref)}.")
        if os.path.isdir(os.path.join(base, *rest)) and not slash:
            return self.redirect(f"{prefix}/{'/'.join(urllib.parse.quote(p) for p in rest)}/")
        # The site's own code runs sandboxed: an opaque origin with no access to the forge
        # session, so a branch cannot act as the visitor in the forge.
        self.extra["Content-Security-Policy"] = SANDBOX
        etag = f'"{sha[:16]}"'
        if self.headers.get("If-None-Match") == etag:
            return self.send(304, b"", headers={"ETag": etag, "Cache-Control": "private, no-cache"})
        ctype = mimetypes.guess_type(path)[0] or "application/octet-stream"
        with open(path, "rb") as f:
            data = f.read()
        if ctype == "text/html":
            text = rewrite_html(data.decode("utf-8", "replace"), prefix)
            data = inject(text, banner(owner, repo, ref, sha)).encode("utf-8")
            ctype += "; charset=utf-8"
        elif ctype == "text/css":
            data = rewrite_css(data.decode("utf-8", "replace"), prefix).encode("utf-8")
            ctype += "; charset=utf-8"
        return self.send(200, data, ctype, {"Cache-Control": "private, no-cache", "ETag": etag})

    def not_found(self, why="Not found, or you cannot see that repository."):
        self.extra["Content-Security-Policy"] = SANDBOX
        return self.send(404, page("Not found", f'<h1>Not found</h1><p>{why}</p>'
                                   '<p><a href="/-/preview/">All previews</a></p>'))

    def index(self, sess):
        cards, bare = [], []
        for full in sorted(sess["repos"]):
            owner, _, repo = full.partition("/")
            rd = repo_dir(owner, repo)
            branch = default_branch(rd) if rd else None
            hit = resolve(rd, [branch]) if branch else None
            if not hit or not site_config(rd, hit[1]):
                bare.append(full)
                continue
            heads = sorted(((n, v) for n, v in refs(rd).items() if not n.startswith("pull/")),
                           key=lambda kv: (kv[0] != branch, -kv[1][1]))[:12]
            links = "".join(f'<a class=b href="{html.escape(preview_prefix(owner, repo, n))}/">{html.escape(n)}</a>'
                            for n, _ in heads)
            cards.append(f'<div class=card><h2><a href="/{html.escape(full)}">{html.escape(full)}</a></h2>{links}</div>')
        body = (f"<h1>Previews</h1><p class=muted>Signed in to the git as {html.escape(sess['user'])}. "
                "Open a branch to see its site. Every repo, branch and pull request has its preview at "
                "<code>/owner/repo/preview/branch/</code>.</p>"
                f"<div class=grid>{''.join(cards) or '<p>No repository has a site yet.</p>'}</div>")
        if bare:
            body += f"<p class=muted>No site found in: {html.escape(', '.join(bare))}</p>"
        return self.send(200, page("Previews", body))


def main():
    host, _, port = CFG["listen"].rpartition(":")
    os.makedirs(CFG["cache"], exist_ok=True)
    srv = ThreadingHTTPServer((host, int(port)), Handler)
    srv.daemon_threads = True
    sys.stderr.write(f"forge-preview on {CFG['listen']} for {CFG['git_host']}\n")
    srv.serve_forever()


if __name__ == "__main__":
    main()
