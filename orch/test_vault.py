"""Tests for vault.py. Run: python -m pytest test_vault.py -q"""
import asyncio, base64, json, sys
from pathlib import Path

import pytest

import vault

pytest.importorskip("cryptography")


class FakeMcp:
    def __init__(self):
        self.tools = {}

    def tool(self):
        def deco(f):
            self.tools[f.__name__] = f
            return f
        return deco


@pytest.fixture
def env(tmp_path):
    mcp, log = FakeMcp(), []
    cfg = {"state_dir": str(tmp_path), "vault_key_file": str(tmp_path / "vault.key"), "vault_allow_use": True}
    v = vault.register(mcp, cfg, strict_audit(log))
    return mcp.tools, v, log, tmp_path


def strict_audit(log):
    def audit(event: str, **fields):                # same shape as gateway.audit
        log.append((event, fields))
    return audit


def run(c):
    return asyncio.run(c)


def test_totp_rfc6238_vector():
    seed = base64.b32encode(b"12345678901234567890").decode()
    assert vault.totp_now(seed, at=59, digits=8) == "94287082"
    assert vault.totp_now(seed.lower(), at=1111111109, digits=8) == "07081804"


def test_scrub_plain_and_base64():
    s = "pw=hunter2secret b64=" + base64.b64encode(b"hunter2secret").decode()
    assert "hunter2secret" not in vault.scrub(s, ["hunter2secret", None, "ab"])
    assert vault.scrub("ab stays", ["ab"]) == "ab stays"


def test_host_matches():
    e = {"hosts": ["example.com"]}
    assert vault.host_matches(e, "https://example.com/login")
    assert vault.host_matches(e, "https://app.example.com")
    assert not vault.host_matches(e, "https://notexample.com")
    assert not vault.host_matches(e, "https://example.com.evil.io/")
    assert not vault.host_matches(e, "http://example.com")


def test_set_list_never_returns_secrets(env):
    tools, v, log, tmp = env
    r = run(tools["vault_set"](title="Bank", username="alex", hosts=["bank.example"], password="S3cret-Value-1",
                               notes="pin 4321 lives here"))
    assert r["has_password"] and r["has_notes"] and not r["has_totp"]
    listed = run(tools["vault_list"]("bank"))
    blob = json.dumps([r, listed, log], default=str)
    assert "S3cret-Value-1" not in blob and "4321" not in blob
    assert listed["logins"][0]["username"] == "alex" and listed["total"] == 1
    assert run(tools["vault_list"]("nomatch"))["logins"] == []


def test_store_is_encrypted_and_private(env):
    tools, v, log, tmp = env
    run(tools["vault_set"](title="Mail", username="u", password="Plain-Text-Marker"))
    raw = v.path.read_bytes()
    assert b"Plain-Text-Marker" not in raw and b"Mail" not in raw
    assert v.get(run(tools["vault_list"]())["logins"][0]["id"])["password"] == "Plain-Text-Marker"


def test_update_keeps_unset_fields_and_generate(env):
    tools, v, log, tmp = env
    r = run(tools["vault_set"](title="Site", username="u1", password="First-Password"))
    r2 = run(tools["vault_set"](id=r["id"], username="u2"))
    assert r2["username"] == "u2" and v.get(r["id"])["password"] == "First-Password"
    r3 = run(tools["vault_set"](id=r["id"], generate_len=24))
    pw = v.get(r["id"])["password"]
    assert len(pw) == 24 and pw != "First-Password" and pw not in json.dumps(r3)
    assert "error" in run(tools["vault_set"](id="missing", username="x"))
    assert "error" in run(tools["vault_set"](username="no title"))


def test_delete_is_switched_off_by_default(env):
    tools, v, log, tmp = env
    r = run(tools["vault_set"](title="Keep"))
    assert "refused" in run(tools["vault_delete"](r["id"]))["error"]
    v.delete(r["id"])
    assert v.find() == [] and r["id"] in v.load()["trash"]


def test_use_passes_env_and_blanks_output(env):
    tools, v, log, tmp = env
    r = run(tools["vault_set"](title="Api", username="svc", password="Zx9-Very-Secret"))
    py = sys.executable.replace("\\", "/")
    cmd = f'"{py}" -c "import os;print(os.environ[\'ORCH_USER\'], os.environ[\'ORCH_PASS\'])"'
    out = run(tools["vault_use"](r["id"], cmd))
    assert out["exit"] == 0 and "svc" in out["output"] and "Zx9-Very-Secret" not in out["output"] and "***" in out["output"]
    assert "Zx9-Very-Secret" not in json.dumps(log, default=str)
    assert "error" in run(tools["vault_use"]("missing", "true"))


def test_use_is_off_unless_the_owner_switches_it_on(tmp_path):
    mcp, log = FakeMcp(), []
    cfg = {"state_dir": str(tmp_path), "vault_key_file": str(tmp_path / "vault.key")}
    vault.register(mcp, cfg, strict_audit(log))
    r = run(mcp.tools["vault_set"](title="Api", username="svc", password="Zx9-Very-Secret"))
    out = run(mcp.tools["vault_use"](r["id"], "echo $ORCH_PASS"))
    assert "refused" in out["error"] and "vault_allow_use" in out["error"]
    assert not [e for e in log if e[0] == "vault_use"]


def test_use_audit_never_holds_a_secret_typed_into_the_command(env):
    tools, v, log, tmp = env
    r = run(tools["vault_set"](title="Api", username="svc", password="Zx9-Very-Secret"))
    run(tools["vault_use"](r["id"], "true Zx9-Very-Secret"))
    assert "Zx9-Very-Secret" not in json.dumps(log, default=str)


def test_mask_spec_blanks_every_secret_job_field():
    spec = {"window": "App", "field": "password", "text": "Zx9-Very-Secret",
            "fields": {"password": "Zx9-Very-Secret"}, "content_b64": "QUJD", "tab": "t1"}
    out = vault.mask_spec(spec)
    assert "Zx9-Very-Secret" not in json.dumps(out)
    assert out["text"] == "<secret>" and out["fields"] == "<secret>" and out["content_b64"] == "<4 b64 chars>"
    assert out["window"] == "App" and out["tab"] == "t1" and spec["text"] == "Zx9-Very-Secret"


def test_gateway_job_audit_goes_through_mask_spec():
    src = (Path(__file__).parent / "gateway.py").read_text("utf-8")
    body = src.split("def submit(", 1)[1].split("async def wait(", 1)[0]
    assert "spec=vault.mask_spec(spec)" in body


def test_import_rows_and_reload(env):
    import vault_import_xlsx as imp
    tools, v, log, tmp = env
    rows = [(1, ["", "Website", "Category", "Address", "User-name", "Password", "Discount Codes", "Open/Closed", "Notes"]),
            (2, ["1", "Shop", "Retail", "https://www.shop.example/login", "me", "Pw-One-1234", "SAVE10", "Open", "ask Bob"]),
            (3, ["", "Heading only"]),
            (4, ["2", "Router", "", "192.168.1.1", "admin", "Pw-Two-1234", "", "", "", "extra cell"])]
    es = imp.rows_to_entries("Main", rows)
    assert [e["src"] for e in es] == ["Main!2", "Main!4"]
    assert es[0]["hosts"] == ["shop.example"] and es[1]["hosts"] == [] and es[1]["url"] == "192.168.1.1"
    assert "retail" in es[0]["tags"] and "open" in es[0]["tags"] and "SAVE10" in es[0]["notes"]
    assert "extra cell" in es[1]["notes"]
    assert imp.load(es, v) == {"added": 2, "updated": 0, "total": 2, "dry": False}
    es[0]["password"] = "Pw-Changed-99"
    assert imp.load(es, v)["updated"] == 2 and len(v.find()) == 2
    shop = v.find("shop")[0]
    assert v.get(shop["id"])["password"] == "Pw-Changed-99" and "Pw-" not in json.dumps(v.find())
    assert imp.host_of("example.com/x") == "example.com" and imp.host_of("My phone app") == ""


def test_list_pages(env):
    tools, v, log, tmp = env
    for i in range(5):
        run(tools["vault_set"](title=f"Site {i}"))
    r = run(tools["vault_list"]("", limit=2, offset=4))
    assert r["total"] == 5 and [x["title"] for x in r["logins"]] == ["Site 4"]


class FakeJob:
    def __init__(self, spec, tmp, answer, status):
        self.spec, self.status, self.kill = spec, status, False
        self.done = asyncio.Event()
        self.log = tmp / "job.log"
        self.log.write_text(answer, "utf-8")
        if status == "done":
            self.done.set()

    def finish(self, code, status=None):
        self.status = status
        self.done.set()


def fill_env(tmp_path, answer='{"filled": ["username", "password"], "submitted": true, "host": "bank.example"}',
             status="done"):
    mcp, log, jobs = FakeMcp(), [], []

    def submit_job(node, kind, spec):
        if node != "lead":
            raise ValueError(f"unknown node {node!r}")
        jobs.append((node, kind, dict(spec), FakeJob(spec, tmp_path, answer, status)))
        return jobs[-1][3]

    async def wait_job(job, seconds):
        pass

    cfg = {"state_dir": str(tmp_path), "vault_key_file": str(tmp_path / "vault.key")}
    vault.register(mcp, cfg, strict_audit(log), submit_job=submit_job, wait_job=wait_job)
    return mcp.tools, log, jobs


def test_fill_sends_secret_to_node_only_and_forgets_it(tmp_path):
    tools, log, jobs = fill_env(tmp_path)
    r = run(tools["vault_set"](title="Bank", username="alex", hosts=["bank.example"], password="Fill-Pass-Marker",
                               totp="GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"))
    out = run(tools["vault_fill"](r["id"], "lead", "TAB1"))
    assert out["filled"] == ["username", "password"]
    node, kind, sent, job = jobs[0]
    assert (node, kind, sent["hosts"], sent["tab"], sent["submit"]) == ("lead", "fill", ["bank.example"], "TAB1", True)
    assert sent["fields"]["password"] == "Fill-Pass-Marker" and len(sent["fields"]["code"]) == 6
    assert "fields" not in job.spec                                   # dropped once the node answered
    assert "Fill-Pass-Marker" not in json.dumps([out, log])
    assert log[-1][0] == "vault_fill" and log[-1][1]["node"] == "lead"


def test_fill_refusals(tmp_path):
    tools, log, jobs = fill_env(tmp_path)
    nohost = run(tools["vault_set"](title="NoHost", username="u", password="Another-Secret-1"))
    ok = run(tools["vault_set"](title="Site", username="u", hosts=["site.example"], password="Another-Secret-2"))
    assert "no hosts" in run(tools["vault_fill"](nohost["id"], "lead"))["error"]
    assert "not on the server" in run(tools["vault_fill"](ok["id"], "server"))["error"]
    assert run(tools["vault_fill"]("nope", "lead"))["error"] == "no such login"
    assert "unknown node" in run(tools["vault_fill"](ok["id"], "elsewhere"))["error"]
    assert jobs == []


def test_fill_timeout_cancels_and_scrubs(tmp_path):
    tools, log, jobs = fill_env(tmp_path, answer="", status="queued")
    r = run(tools["vault_set"](title="Site", username="u", hosts=["site.example"], password="Another-Secret-3"))
    out = run(tools["vault_fill"](r["id"], "lead"))
    assert "nothing was sent" in out["error"]
    job = jobs[0][3]
    assert job.kill and job.done.is_set() and "fields" not in job.spec
    tools, log, jobs = fill_env(tmp_path, answer="oops Another-Secret-3 leaked")
    out = run(tools["vault_fill"](r["id"], "lead"))
    assert "Another-Secret-3" not in json.dumps(out) and "***" in out["error"]


def test_url_saved_and_listed(env):
    tools, v, log, tmp = env
    r = run(tools["vault_set"](title="Shop", hosts=["example.com"], url="https://login.example.com/in"))
    assert r["url"] == "https://login.example.com/in"
    listed = run(tools["vault_list"]())
    assert listed["logins"][0]["url"] == "https://login.example.com/in"
    assert run(tools["vault_list"]("login.example"))["total"] == 1


def test_url_fills_missing_hosts(env):
    tools, v, log, tmp = env
    r = run(tools["vault_set"](title="Shop", url="https://Shop.Example.org:8443/x"))
    assert r["hosts"] == ["shop.example.org"]


def test_url_refused(env):
    tools, v, log, tmp = env
    bad_http = run(tools["vault_set"](title="Http", hosts=["example.com"], url="http://example.com/"))
    assert "error" in bad_http
    r = run(tools["vault_set"](title="Good", hosts=["example.com"], url="https://example.com/"))
    bad_host = run(tools["vault_set"](id=r["id"], url="https://evil.test/"))
    assert "error" in bad_host
    listed = run(tools["vault_list"]())
    assert listed["total"] == 1 and listed["logins"][0]["url"] == "https://example.com/"


def cli_env(tmp_path, n=1):
    v = vault.Vault(tmp_path / "vault" / "vault.bin", tmp_path / "vault.key")
    for i in range(n):
        v.set(title="Bank" if n == 1 else f"Site {i + 1}", username="me", password="pw-SECRET-1",
              totp="JBSWY3DPEHPK3PXP", notes="pin hint: blue")
    return {"state_dir": str(tmp_path), "vault_key_file": str(tmp_path / "vault.key")}, []


def test_cli_notes_only_at_a_terminal_and_never_the_password(tmp_path):
    cfg, lines = cli_env(tmp_path)
    assert vault.cli(["notes", "bank"], cfg, lines.append, tty=True) == 0
    text = "".join(lines)
    assert "pin hint: blue" in text and "Bank" in text
    assert "pw-SECRET-1" not in text and "JBSWY3DPEHPK3PXP" not in text
    lines.clear()
    assert vault.cli(["notes", "bank"], cfg, lines.append, tty=False) == 3
    assert "pin hint" not in "".join(lines)
    assert vault.cli(["notes", "bank"], cfg, lines.append) == 3          # pytest has no terminal: the default refuses


def test_cli_notes_needs_a_narrow_query_and_usage(tmp_path):
    cfg, lines = cli_env(tmp_path, 6)
    assert vault.cli(["notes", "site"], cfg, lines.append, tty=True) == 1
    assert "pin hint" not in "".join(lines)
    assert vault.cli(["notes", "nomatch"], cfg, lines.append, tty=True) == 1
    assert vault.cli([], cfg, lines.append, tty=True) == 2


def test_paste_sends_one_value_to_node_and_forgets_it(tmp_path):
    tools, log, jobs = fill_env(tmp_path, answer='{"ok": true, "window": "Acme VPN", "control": "Edit"}')
    r = run(tools["vault_set"](title="VPN", username="alex", password="Paste-Pass-Marker",
                               totp="GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"))
    out = run(tools["vault_paste"](r["id"], "lead", "Acme VPN"))
    assert out == {"ok": True, "window": "Acme VPN", "control": "Edit"}
    node, kind, sent, job = jobs[0]
    assert (node, kind, sent["window"], sent["field"], sent["control"]) == ("lead", "paste", "Acme VPN", "password", -1)
    assert sent["text"] == "Paste-Pass-Marker" and "text" not in job.spec
    assert "Paste-Pass-Marker" not in json.dumps([out, log])
    assert log[-1][0] == "vault_paste" and log[-1][1]["field"] == "password"
    run(tools["vault_paste"](r["id"], "lead", "Acme VPN", "code"))
    assert len(jobs[1][2]["text"]) == 6 and jobs[1][2]["text"].isdigit()


def test_paste_refusals(tmp_path):
    tools, log, jobs = fill_env(tmp_path)
    r = run(tools["vault_set"](title="Site", username="u", password="Another-Secret-4"))
    assert "not on the server" in run(tools["vault_paste"](r["id"], "server", "X"))["error"]
    assert "field is" in run(tools["vault_paste"](r["id"], "lead", "X", "notes"))["error"]
    assert run(tools["vault_paste"]("nope", "lead", "X"))["error"] == "no such login"
    assert "no code" in run(tools["vault_paste"](r["id"], "lead", "X", "code"))["error"]
    assert "unknown node" in run(tools["vault_paste"](r["id"], "elsewhere", "X"))["error"]
    assert jobs == []


def test_paste_timeout_cancels(tmp_path):
    tools, log, jobs = fill_env(tmp_path, answer="", status="queued")
    r = run(tools["vault_set"](title="Site", username="u", password="Another-Secret-5"))
    out = run(tools["vault_paste"](r["id"], "lead", "X"))
    assert "nothing was sent" in out["error"]
    job = jobs[0][3]
    assert job.kill and job.done.is_set() and "text" not in job.spec
