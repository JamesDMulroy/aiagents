#!/usr/bin/env python3
"""One-time Google enrollment for the orch gateway (device flow -- approve on a phone, headless-friendly).

The owner does this once:
  1. Google Cloud Console -> create an OAuth client of type "TV and Limited Input devices"; enable the Gmail,
     Calendar and Drive APIs; on the OAuth consent screen (External, Testing) add yourself as a test user.
  2. Put the client's id and secret in /etc/orch/secrets.env:
         GOOGLE_CLIENT_ID=...
         GOOGLE_CLIENT_SECRET=...
  3. On the server:  python3 google_auth.py   (in the gateway's folder)
     Open the printed URL on any phone or PC, enter the code, approve. This stores GOOGLE_REFRESH_TOKEN.

Nothing secret is printed; the refresh token is written straight into the secrets file (0600). The gateway reads
the secrets file live, so Google goes active without a restart once this finishes.
"""
import json, os, sys, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path

DEVICE_URL = "https://oauth2.googleapis.com/device/code"
TOKEN_URL = "https://oauth2.googleapis.com/token"
SCOPES = " ".join([
    "https://mail.google.com/",
    "https://www.googleapis.com/auth/calendar",
    "https://www.googleapis.com/auth/drive",
    "https://www.googleapis.com/auth/userinfo.email",
])


def read_secrets(path: str) -> dict:
    d = {}
    try:
        for line in Path(path).read_text(encoding="utf-8").splitlines():
            k, sep, v = line.partition("=")
            if sep:
                d[k.strip()] = v.strip().strip("'\"")
    except OSError:
        pass
    return d


def set_secret(path: str, name: str, value: str):
    p = Path(path)
    lines = p.read_text(encoding="utf-8").splitlines() if p.exists() else []
    out, done = [], False
    for line in lines:
        k, sep, _ = line.partition("=")
        if sep and k.strip() == name:
            out.append(f"{name}={value}")
            done = True
        else:
            out.append(line)
    if not done:
        out.append(f"{name}={value}")
    tmp = p.with_suffix(p.suffix + ".tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    os.replace(tmp, p)
    try:
        os.chmod(p, 0o600)
    except OSError:
        pass


def post(url: str, data: dict):
    req = urllib.request.Request(url, data=urllib.parse.urlencode(data).encode(),
                                 headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read().decode("utf-8", "replace") or "{}")
    except OSError as e:
        return 0, {"error": str(e)}


def main():
    secrets = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("ORCH_SECRETS", "/etc/orch/secrets.env")
    s = read_secrets(secrets)
    cid, csec = s.get("GOOGLE_CLIENT_ID"), s.get("GOOGLE_CLIENT_SECRET")
    if not cid or not csec:
        sys.exit(f"put GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET in {secrets} first (see the top of this file)")
    st, dev = post(DEVICE_URL, {"client_id": cid, "scope": SCOPES})
    if st != 200 or "device_code" not in dev:
        sys.exit(f"device-code request failed ({st}): {dev}")
    url = dev.get("verification_url") or dev.get("verification_uri")
    print("\n  Open this on your phone:  " + url)
    print("  Enter this code:          " + dev["user_code"] + "\n")
    print("  Waiting for approval (Ctrl-C to stop)...", flush=True)
    interval = int(dev.get("interval", 5))
    deadline = time.time() + int(dev.get("expires_in", 1800))
    while time.time() < deadline:
        time.sleep(interval)
        st, tok = post(TOKEN_URL, {"client_id": cid, "client_secret": csec, "device_code": dev["device_code"],
                                   "grant_type": "urn:ietf:params:oauth:grant-type:device_code"})
        if st == 200 and tok.get("refresh_token"):
            set_secret(secrets, "GOOGLE_REFRESH_TOKEN", tok["refresh_token"])
            print("\n  Done. GOOGLE_REFRESH_TOKEN stored in " + secrets + " (0600).")
            print("  Google is now live on the gateway -- try google_status. No restart needed.\n")
            return
        err = tok.get("error")
        if err == "authorization_pending":
            continue
        if err == "slow_down":
            interval += 5
            continue
        sys.exit(f"\nstopped: {err or tok}")
    sys.exit("\ntimed out waiting for approval")


if __name__ == "__main__":
    main()
