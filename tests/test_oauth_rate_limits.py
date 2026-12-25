"""The sign-in server limits how often one address may call /register and /token."""
import asyncio
import importlib.util
import json
from pathlib import Path

import pytest

pytest.importorskip("starlette")
ROOT = Path(__file__).resolve().parents[1]


def _load():
    spec = importlib.util.spec_from_file_location("orch_oauth_rl", ROOT / "orch" / "oauth.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _server(tmp_path, limits=None, audit=None):
    cfg = {"oauth": {"issuer": "https://gw.example", "accounts": ["a"], "ip_allow": "off",
                     "password_file": str(tmp_path / "pw.json")}}
    if limits is not None:
        cfg["oauth"]["rate_limits"] = limits
    return _load().OAuth(cfg, tmp_path, audit=audit or (lambda *a, **k: None))


def _post(server, path, ip, body=b"{}"):
    sent = []
    scope = {"type": "http", "method": "POST", "path": path, "raw_path": path.encode(), "query_string": b"",
             "headers": [(b"cf-connecting-ip", ip.encode()), (b"content-type", b"application/json")],
             "client": ("127.0.0.1", 1), "server": ("gw", 443), "scheme": "https", "http_version": "1.1"}
    state = {"done": False}

    async def receive():
        if state["done"]:
            return {"type": "http.disconnect"}
        state["done"] = True
        return {"type": "http.request", "body": body, "more_body": False}

    async def send(msg):
        sent.append(msg)

    asyncio.run(server.route(scope, receive, send))
    start = next(m for m in sent if m["type"] == "http.response.start")
    return start["status"], {k.decode(): v.decode() for k, v in start["headers"]}


def test_default_limits_exist(tmp_path):
    s = _server(tmp_path)
    assert s.rate["/register"][0] > 0 and s.rate["/token"][0] > 0


def test_register_is_refused_after_the_limit(tmp_path):
    notes = []
    s = _server(tmp_path, {"/register": [3, 3600]}, audit=lambda e, **k: notes.append(e))
    codes = [_post(s, "/register", "203.0.113.9")[0] for _ in range(5)]
    assert codes[:3] == [400, 400, 400]           # empty body: reached the handler
    assert codes[3:] == [429, 429]
    status, headers = _post(s, "/register", "203.0.113.9")
    assert status == 429 and int(headers["retry-after"]) >= 1
    assert notes.count("oauth_rate_limited") == 1  # one audit line, not one per refused call


def test_other_addresses_and_paths_are_not_affected(tmp_path):
    s = _server(tmp_path, {"/register": [1, 3600], "/token": [2, 60]})
    assert _post(s, "/register", "203.0.113.1")[0] == 400
    assert _post(s, "/register", "203.0.113.1")[0] == 429
    assert _post(s, "/register", "203.0.113.2")[0] == 400
    assert _post(s, "/token", "203.0.113.1", b"")[0] != 429


def test_window_expires(tmp_path):
    s = _server(tmp_path, {"/token": [2, 60]})
    assert s.rate_wait("/token", "x", now=1000.0) == 0
    assert s.rate_wait("/token", "x", now=1001.0) == 0
    assert 1 <= s.rate_wait("/token", "x", now=1002.0) <= 60
    assert s.rate_wait("/token", "x", now=1061.0) == 0


def test_zero_switches_a_limit_off(tmp_path):
    s = _server(tmp_path, {"/token": [0, 60]})
    assert all(s.rate_wait("/token", "x", now=1000.0 + i) == 0 for i in range(500))


def test_memory_stays_bounded(tmp_path):
    s = _server(tmp_path, {"/token": [5, 60]})
    for i in range(12000):
        s.rate_wait("/token", f"ip{i}", now=1000.0 + i * 0.001)
    assert len(s.calls) <= 5001


def test_forwarded_address_counts_only_from_a_trusted_proxy(tmp_path):
    s = _server(tmp_path, {})
    head = [(b"cf-connecting-ip", b"203.0.113.7")]
    assert s._ip({"headers": head, "client": ("127.0.0.1", 1)}) == "203.0.113.7"
    assert s._ip({"headers": head, "client": ("198.51.100.4", 1)}) == "198.51.100.4"
    assert s._ip({"headers": [(b"cf-connecting-ip", b"not an address")], "client": ("127.0.0.1", 1)}) == "127.0.0.1"


def test_a_flood_of_addresses_does_not_clear_everyone(tmp_path):
    s = _server(tmp_path, {"/token": [2, 60]})
    for i in range(5001):
        s.rate_wait("/token", "a%d" % i, now=1000.0 + i / 1000)
    assert s.rate_wait("/token", "busy", now=1006.0) == 0
    assert s.rate_wait("/token", "busy", now=1006.1) == 0
    for i in range(5001, 7600):
        s.rate_wait("/token", "a%d" % i, now=1007.0 + i / 100000)
    assert len(s.calls) <= 5001
    assert s.rate_wait("/token", "busy", now=1008.0) > 0


def test_ipv6_is_limited_by_its_64_and_mapped_loopback_is_a_proxy(tmp_path):
    s = _server(tmp_path, {"/token": [1, 60]})
    assert s.rate_wait("/token", "2001:db8:1:2::1", now=10.0) == 0
    assert s.rate_wait("/token", "2001:db8:1:2:ffff::9", now=11.0) > 0
    assert s.rate_wait("/token", "2001:db8:1:3::1", now=11.0) == 0
    head = [(b"cf-connecting-ip", b"203.0.113.7")]
    assert s._ip({"headers": head, "client": ("::ffff:127.0.0.1", 1)}) == "203.0.113.7"


def test_a_cdn_edge_listed_as_trusted_names_the_real_caller(tmp_path):
    head = [(b"cf-connecting-ip", b"203.0.113.7")]
    edge = {"headers": head, "client": ("198.51.100.4", 1)}
    assert _server(tmp_path, {})._ip(edge) == "198.51.100.4"
    cfg = {"oauth": {"issuer": "https://gw.example", "accounts": ["a"], "ip_allow": "off",
                     "password_file": str(tmp_path / "pw.json"),
                     "trusted_proxies": ["127.0.0.0/8", "198.51.100.0/24"]}}
    s = _load().OAuth(cfg, tmp_path, audit=lambda *a, **k: None)
    assert s._ip(edge) == "203.0.113.7"
    assert s._ip({"headers": head, "client": ("192.0.2.9", 1)}) == "192.0.2.9"
