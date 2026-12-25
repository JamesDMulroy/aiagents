"""Tests for orch/apikeys.py — the static API-key manager.

Run: python -m pytest orch/test_apikeys.py -q   (from the repository root)
The worker writes apikeys.py to satisfy these; this file is the contract.
"""
import json
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent          # orch/
APIKEYS = HERE / "apikeys.py"


def _run(store, *args):
    env = dict(os.environ)
    env["ORCH_APIKEYS"] = str(store)
    return subprocess.run(
        [sys.executable, str(APIKEYS), *args],
        capture_output=True, text=True, env=env,
    )


def _import(store, monkeypatch):
    monkeypatch.setenv("ORCH_APIKEYS", str(store))
    sys.path.insert(0, str(HERE))
    import importlib
    import apikeys
    importlib.reload(apikeys)
    return apikeys


def test_add_prints_id_and_plaintext_once(tmp_path):
    store = tmp_path / "ak.json"
    r = _run(store, "add", "demo")
    assert r.returncode == 0, r.stderr
    lines = [ln.strip() for ln in r.stdout.splitlines() if ln.strip()]
    id_line = next(ln for ln in lines if ln.startswith("id:"))
    key_line = next(ln for ln in lines if ln.startswith("key:"))
    assert key_line.split(None, 1)[1].startswith("sk-orch-")
    # store must exist and must NOT contain the plaintext
    data = json.loads(store.read_text())
    assert len(data["keys"]) == 1
    rec = data["keys"][0]
    assert rec["label"] == "demo"
    assert rec["disabled"] is False
    assert "sk-orch-" not in store.read_text()  # only the hash is stored
    assert rec["id"] == id_line.split(None, 1)[1]


def test_list_hides_secrets(tmp_path):
    store = tmp_path / "ak.json"
    _run(store, "add", "alpha")
    r = _run(store, "list")
    assert r.returncode == 0
    assert "alpha" in r.stdout
    assert "sk-orch-" not in r.stdout
    data = json.loads(store.read_text())
    assert data["keys"][0]["hash"] not in r.stdout


def test_verify_roundtrip_and_wrong(tmp_path):
    store = tmp_path / "ak.json"
    out = _run(store, "add", "svc").stdout
    key = next(l.split(None, 1)[1].strip() for l in out.splitlines() if l.strip().startswith("key:"))
    ok = _run(store, "verify", key)
    assert ok.returncode == 0 and ok.stdout.strip().startswith("ok ")
    bad = _run(store, "verify", "sk-orch-NOPE")
    assert bad.returncode == 1 and bad.stdout.strip() == "no"


def test_revoke_disables(tmp_path):
    store = tmp_path / "ak.json"
    out = _run(store, "add", "temp").stdout
    kid = next(l.split(None, 1)[1].strip() for l in out.splitlines() if l.strip().startswith("id:"))
    key = next(l.split(None, 1)[1].strip() for l in out.splitlines() if l.strip().startswith("key:"))
    rv = _run(store, "revoke", kid)
    assert rv.returncode == 0 and kid in rv.stdout
    # after revoke, verify must fail
    assert _run(store, "verify", key).returncode == 1
    # revoking an unknown id exits non-zero
    assert _run(store, "revoke", "deadbeef").returncode == 1


def test_module_helpers(tmp_path, monkeypatch):
    store = tmp_path / "ak.json"
    out = _run(store, "add", "modtest").stdout
    key = next(l.split(None, 1)[1].strip() for l in out.splitlines() if l.strip().startswith("key:"))
    ak = _import(store, monkeypatch)
    s = ak.load_store()
    assert isinstance(s, dict) and "keys" in s
    assert ak.verify_key(key) is not None
    assert ak.verify_key("sk-orch-bogus") is None


def test_missing_store_is_empty(tmp_path, monkeypatch):
    store = tmp_path / "does-not-exist.json"
    ak = _import(store, monkeypatch)
    assert ak.load_store() == {"keys": []}
    assert ak.verify_key("sk-orch-anything") is None
