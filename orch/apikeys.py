"""Manage hashed static API keys for the orchestration gateway."""

import argparse
import hashlib
import hmac
import json
import os
import secrets
import sys
import time


DEFAULT_PATH = "/etc/orch/apikeys.json"


def _path(path=None):
    return path or os.environ.get("ORCH_APIKEYS") or DEFAULT_PATH


def load_store(path=None):
    """Load the key store, treating a missing file as an empty store."""
    filename = _path(path)
    try:
        with open(filename, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError:
        return {"keys": []}


def _save_store(store, path=None):
    filename = _path(path)
    parent = os.path.dirname(os.path.abspath(filename))
    os.makedirs(parent, exist_ok=True)
    temporary = filename + ".tmp-" + secrets.token_hex(8)
    try:
        with open(temporary, "w", encoding="utf-8") as handle:
            json.dump(store, handle, separators=(",", ":"))
            handle.write("\n")
        os.chmod(temporary, 0o600)
        os.replace(temporary, filename)
        os.chmod(filename, 0o600)
    finally:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def verify_key(key, store=None):
    """Return the id of a live record matching *key*, or None."""
    if store is None:
        store = load_store()
    digest = hashlib.sha256(key.encode("utf-8")).hexdigest()
    for record in store.get("keys", []):
        if record.get("disabled", False):
            continue
        if hmac.compare_digest(record.get("hash", ""), digest):
            return record.get("id")
    return None


def _add(label):
    store = load_store()
    key = "sk-orch-" + secrets.token_urlsafe(32)
    digest = hashlib.sha256(key.encode("utf-8")).hexdigest()
    record = {
        "id": digest[:8],
        "label": label,
        "hash": digest,
        "created": int(time.time()),
        "disabled": False,
    }
    store.setdefault("keys", []).append(record)
    _save_store(store)
    print("id: " + record["id"])
    print("key: " + key)


def _list():
    for record in load_store().get("keys", []):
        created = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(record["created"]))
        disabled = "true" if record.get("disabled", False) else "false"
        print(f'{record.get("id", "")}  {record.get("label", "")}  '
              f"created={created}  disabled={disabled}")


def _revoke(key_id):
    store = load_store()
    for record in store.get("keys", []):
        if record.get("id") == key_id:
            record["disabled"] = True
            _save_store(store)
            print("revoked " + key_id)
            return 0
    print("not found " + key_id)
    return 1


def main(argv=None):
    parser = argparse.ArgumentParser(prog="apikeys")
    commands = parser.add_subparsers(dest="command", required=True)
    add = commands.add_parser("add")
    add.add_argument("label")
    commands.add_parser("list")
    revoke = commands.add_parser("revoke")
    revoke.add_argument("id")
    verify = commands.add_parser("verify")
    verify.add_argument("key")
    args = parser.parse_args(argv)

    if args.command == "add":
        _add(args.label)
        return 0
    if args.command == "list":
        _list()
        return 0
    if args.command == "revoke":
        return _revoke(args.id)
    match = verify_key(args.key)
    if match is None:
        print("no")
        return 1
    print("ok " + match)
    return 0


if __name__ == "__main__":
    sys.exit(main())
