"""Tests for forge-preview: run with  python -m pytest -q forge-preview/tests"""
import http.client
import json
import os
import subprocess
import sys
import threading
import urllib.parse
from http.server import ThreadingHTTPServer

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import forge_preview as fp  # noqa: E402

GIT = "git.example.test"
FORGE = "i_like_gitea=good"


def sh(cwd, *args):
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True)


def write(root, rel, text):
    path = os.path.join(root, rel)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


@pytest.fixture()
def forge(tmp_path, monkeypatch):
    repos, work = tmp_path / "repos", tmp_path / "work"
    bare = repos / "acme" / "web.git"
    os.makedirs(bare)
    sh(bare, "init", "--bare", "-q", "-b", "main")
    os.makedirs(work)
    sh(work, "init", "-q", "-b", "main")
    sh(work, "config", "user.email", "t@example.test")
    sh(work, "config", "user.name", "t")
    write(work, "site/index.html", '<html><body><a href="/about.html">About</a>'
          '<img src="/img/x.png" srcset="/img/x.png 1x, /img/x2.png 2x">'
          '<a href="//cdn.example/x">cdn</a><a href="https://other.example/">o</a></body></html>')
    write(work, "site/about.html", "<html><body>about</body></html>")
    write(work, "site/blog/post.html", "<html><body>post</body></html>")
    write(work, "site/style.css", "body{background:url(/img/bg.png)} @import '/more.css';")
    write(work, "README.md", "x")
    sh(work, "add", "-A")
    sh(work, "commit", "-q", "-m", "one")
    sh(work, "checkout", "-q", "-b", "feature/new-look")
    write(work, "site/index.html", "<html><body>NEW LOOK</body></html>")
    write(work, ".forgejo/preview.json", json.dumps({"root": "site"}))
    sh(work, "add", "-A")
    sh(work, "commit", "-q", "-m", "two")
    sh(work, "push", "-q", str(bare), "main", "feature/new-look")
    sh(bare, "update-ref", "refs/pull/3/head", "refs/heads/feature/new-look")
    # a second repo the test user may NOT see
    other = repos / "acme" / "secret.git"
    os.makedirs(other)
    sh(other, "init", "--bare", "-q", "-b", "main")
    sh(work, "push", "-q", str(other), "main")

    monkeypatch.setitem(fp.CFG, "repos", str(repos))
    monkeypatch.setitem(fp.CFG, "cache", str(tmp_path / "cache"))
    monkeypatch.setitem(fp.CFG, "git_host", GIT)
    monkeypatch.setitem(fp.CFG, "forge_cookie", "i_like_gitea")
    fp.SESSIONS.clear(), fp.ACCESS.clear(), fp._REFS.clear(), fp._SITES.clear()

    def fake_forge(path, cookie):
        if "i_like_gitea=good" not in cookie:
            return 303, None, ""
        if path == "/user/settings":
            return 200, None, '<input id="username" name="name" value="alex">'
        if path.startswith("/repo/search"):
            data = {"ok": True, "data": [{"repository": {"full_name": "acme/web"}}]}
            return 200, data, json.dumps(data)
        return 404, None, ""

    monkeypatch.setattr(fp, "forge_get", fake_forge)
    return str(bare)


@pytest.fixture()
def server(forge):
    srv = ThreadingHTTPServer(("127.0.0.1", 0), fp.Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    yield srv.server_address[1]
    srv.shutdown()


def req(port, path, cookie="", dest=None, host=GIT):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    headers = {"Host": host, "Cookie": cookie}
    if dest:
        headers["Sec-Fetch-Dest"] = dest
    c.request("GET", path, headers=headers)
    r = c.getresponse()
    body = r.read().decode("utf-8", "replace")
    return r.status, dict(r.getheaders()), body


def login(port, path="/-/preview/"):
    """A signed-in page load: returns the fp_sid cookie the gateway set."""
    s, h, _ = req(port, path, FORGE, "document")
    assert s in (200, 302) and "SameSite=None" in h["Set-Cookie"] and "Secure" in h["Set-Cookie"]
    return h["Set-Cookie"].split(";")[0]


# ---- pure functions ----

def test_resolve_longest_branch_prefix(forge):
    ref, sha, rest = fp.resolve(forge, ["feature", "new-look", "about.html"])
    assert ref == "feature/new-look" and len(sha) == 40 and rest == ["about.html"]
    assert fp.resolve(forge, ["pull", "3"])[0] == "pull/3"
    assert fp.resolve(forge, ["main"])[2] == []
    assert fp.resolve(forge, ["nope", "x"]) is None
    assert fp.resolve(forge, [sha[:10], "a"])[1] == sha


def test_site_config_autodetect_and_file(forge):
    assert fp.site_config(forge, fp.resolve(forge, ["main"])[1]) == {"root": "site"}
    assert fp.site_config(forge, fp.resolve(forge, ["feature", "new-look"])[1]) == {"root": "site"}


def test_bad_root_is_ignored():
    assert fp.clean_root("../etc") is None and fp.clean_root("a/../b") is None and fp.clean_root("/site") == "site"
    assert fp.clean_root("site/") == "site" and fp.clean_root(".") == ""


def test_rewrite_html_prefixes_root_links_only():
    pre = "/acme/web/preview/main"
    out = fp.rewrite_html('<a href="/a">x</a><img src=\'/i.png\' srcset="/i.png 1x, /j.png 2x">'
                          '<a href="//cdn/x"></a><a href="https://o/"></a><a href="rel.html"></a>'
                          '<div style="background:url(/bg.png)"></div>', pre)
    assert f'href="{pre}/a"' in out and f"src='{pre}/i.png'" in out
    assert f'srcset="{pre}/i.png 1x, {pre}/j.png 2x"' in out
    assert 'href="//cdn/x"' in out and 'href="https://o/"' in out and 'href="rel.html"' in out
    assert f"url({pre}/bg.png)" in out


def test_preview_prefix():
    assert fp.preview_prefix("acme", "web", "feature/new look") == "/acme/web/preview/feature/new%20look"


def test_safe_file_blocks_traversal(tmp_path):
    base = tmp_path / "b"
    os.makedirs(base / "d")
    (base / "d" / "index.html").write_text("i")
    (base / "p.html").write_text("p")
    (tmp_path / "secret.txt").write_text("s")
    assert fp.safe_file(str(base), ["d"]).endswith("index.html")
    assert fp.safe_file(str(base), ["p"]).endswith("p.html")
    assert fp.safe_file(str(base), ["..", "secret.txt"]) is None


def test_clean_next_blocks_open_redirect():
    assert fp.clean_next("//evil.example/x") == "/"
    assert fp.clean_next("https://evil.example") == "/"
    assert fp.clean_next("/\\evil") == "/"
    assert fp.clean_next("/acme/web/preview/main/?a=1") == "/acme/web/preview/main/?a=1"


# ---- end to end: everything lives on the git host ----

def test_signed_out_page_load_goes_to_forge_login(server):
    s, h, _ = req(server, "/acme/web/preview/main/", "", "document")
    assert s == 302 and h["Location"] == "/user/login?redirect_to=%2Facme%2Fweb%2Fpreview%2Fmain%2F"
    s, h, _ = req(server, "/-/preview/", "", "document")
    assert s == 302 and h["Location"].startswith("/user/login?redirect_to=")


def test_page_load_with_forge_login_serves_site_in_sandbox(server):
    s, h, body = req(server, "/acme/web/preview/main/", FORGE, "document")
    assert s == 200 and "SameSite=None" in h["Set-Cookie"]
    assert h["Content-Security-Policy"].startswith("sandbox") and "allow-same-origin" not in h["Content-Security-Policy"]
    assert 'href="/acme/web/preview/main/about.html"' in body and "__forge_preview" in body
    assert 'href="/-/preview/"' in body and "noindex" in h.get("X-Robots-Tag", "")


def test_subresources_use_fp_sid_not_forge_cookie(server):
    """A sandboxed page's requests carry only fp_sid; the forge cookie alone must not work for them."""
    assert req(server, "/acme/web/preview/main/style.css", FORGE, "style")[0] == 404
    cookie = login(server)
    s, h, css = req(server, "/acme/web/preview/main/style.css", cookie, "style")
    assert s == 200 and "url(/acme/web/preview/main/img/bg.png)" in css
    assert "'/acme/web/preview/main/more.css'" in css and "sandbox" in h["Content-Security-Policy"]
    assert req(server, "/acme/web/preview/main/blog/post", cookie, "iframe")[0] == 200


def test_missing_file_is_404_never_elsewhere(server):
    cookie = login(server)
    for path in ["/acme/web/preview/main/missing.png", "/acme/web/preview/feature/new-look/img/photo.jpg"]:
        s, h, _ = req(server, path, cookie, "image")
        assert s == 404 and "Location" not in h


def test_no_response_is_shared_cacheable(server):
    """Cloudflare caches .png/.js URLs by default; every answer must say private."""
    cookie = login(server)
    for path, ck, dest in [("/acme/web/preview/main/logo.png", "", "image"),
                           ("/acme/web/preview/main/missing.png", cookie, "image"),
                           ("/acme/secret/preview/main/x.js", cookie, "script"),
                           ("/acme/web/preview/main/style.css", cookie, "style"),
                           ("/acme/web/preview/main/", FORGE, "document"), ("/-/preview/", cookie, "document")]:
        s, h, _ = req(server, path, ck, dest)
        assert h.get("Cache-Control", "").startswith("private"), (path, s, h.get("Cache-Control"))


def test_branch_with_slash_and_pull_request(server):
    s, _, body = req(server, "/acme/web/preview/feature/new-look/", FORGE, "document")
    assert s == 200 and "NEW LOOK" in body
    assert "NEW LOOK" in req(server, "/acme/web/preview/pull/3/", FORGE, "document")[2]


def test_redirects_preview_root_and_missing_slash(server):
    s, h, _ = req(server, "/acme/web/preview", FORGE, "document")
    assert s == 302 and h["Location"] == "/acme/web/preview/main/"
    s, h, _ = req(server, "/acme/web/preview/feature/new-look", FORGE, "document")
    assert s == 302 and h["Location"] == "/acme/web/preview/feature/new-look/"
    s, h, _ = req(server, "/-/preview", FORGE, "document")
    assert s == 302 and h["Location"] == "/-/preview/"


def test_repo_not_granted_is_404(server):
    assert req(server, "/acme/secret/preview/main/", FORGE, "document")[0] == 404


def test_signing_out_of_forge_ends_preview(server, monkeypatch):
    cookie = login(server)
    sess = next(iter(fp.SESSIONS.values()))
    sess["checked"] -= fp.ACCESS_TTL + 1
    s, h, _ = req(server, "/acme/web/preview/main/", cookie + "; i_like_gitea=gone", "document")
    assert s == 302 and h["Location"].startswith("/user/login")
    assert not fp.SESSIONS and req(server, "/acme/web/preview/main/style.css", cookie, "style")[0] == 404


def test_other_hosts_are_refused(server):
    assert req(server, "/acme/web/preview/main/", FORGE, "document", host="preview.example.test")[0] == 404


def test_index_lists_sites(server):
    s, _, body = req(server, "/-/preview/", FORGE, "document")
    assert s == 200 and "acme/web" in body and "/acme/web/preview/feature/new-look/" in body
    assert "acme/secret" not in body


def test_has_endpoint_for_forge_button(server):
    q = "/-/preview/has?path=" + urllib.parse.quote("/acme/web/src/branch/feature/new-look/site", safe="")
    s, _, body = req(server, q, FORGE, "empty")
    assert s == 200 and json.loads(body)["url"] == "/acme/web/preview/feature/new-look/"
    body = req(server, "/-/preview/has?path=%2Facme%2Fweb%2Fpulls%2F3", FORGE, "empty")[2]
    assert json.loads(body)["url"] == "/acme/web/preview/pull/3/"
    body = req(server, "/-/preview/has?path=%2Facme%2Fweb", FORGE, "empty")[2]
    assert json.loads(body)["url"] == "/acme/web/preview/main/"
    assert json.loads(req(server, "/-/preview/has?path=%2Facme%2Fweb")[2])["url"] is None
    assert json.loads(req(server, "/-/preview/has?path=%2Facme%2Fsecret", FORGE)[2])["url"] is None
