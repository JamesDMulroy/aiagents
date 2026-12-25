#!/usr/bin/env python3
"""Cloud API tools for the orch gateway: Hetzner Cloud and Cloudflare. The gateway adds the API token itself;
the caller never sees it.

Settings in /etc/orch/config.json: secrets_file "/etc/orch/secrets.env" (KEY=value lines: HETZNER_API_TOKEN,
CF_API_TOKEN, CF_ZONE_TOKEN, CF_GLOBAL_KEY, CF_AUTH_EMAIL, CF_ACCOUNT_ID), cloud_allow_destructive false (true lifts the refusals below),
hetzner_api / cloudflare_api (base addresses; for tests).
"""
import asyncio, json, re, urllib.error, urllib.request
from pathlib import Path
from urllib.parse import urlencode

# Refused unless cloud_allow_destructive: one wrong call here loses a machine, its disk or the way into it.
HETZNER_REFUSED = re.compile(r"/actions/(rebuild|reset_password|enable_rescue|request_console|poweroff|shutdown|"
                             r"reboot|reset|change_type|detach|detach_from_network|attach_iso|detach_iso|"
                             r"set_rules|apply_to_resources|remove_from_resources|unassign|disable_backup|"
                             r"delete_protection|change_protection)$")
CLOUDFLARE_REFUSED = re.compile(r"^/(zones|accounts)/[^/]+/?$")          # DELETE of a whole zone or account


def register(mcp, cfg: dict, audit):
    secrets_file = Path(cfg.get("secrets_file", "/etc/orch/secrets.env"))
    cap = int(cfg.get("max_return_chars", 20000))
    free = bool(cfg.get("cloud_allow_destructive", False))
    bases = {"hetzner": cfg.get("hetzner_api", "https://api.hetzner.cloud/v1").rstrip("/"),
             "cloudflare": cfg.get("cloudflare_api", "https://api.cloudflare.com/client/v4").rstrip("/")}

    def secret(name: str) -> str:
        try:
            for line in secrets_file.read_text(encoding="utf-8").splitlines():
                k, sep, v = line.partition("=")
                if sep and k.strip() == name:
                    return v.strip().strip("'\"")
        except OSError:
            pass
        return ""

    def send(method: str, url: str, token: str, body) -> dict:
        data = json.dumps(body).encode() if body else None
        email = secret("CF_AUTH_EMAIL") if token == secret("CF_GLOBAL_KEY") else ""    # the account key signs in by email + key
        req = urllib.request.Request(url, data=data, method=method, headers={
            **({"X-Auth-Email": email, "X-Auth-Key": token} if email else {"Authorization": f"Bearer {token}"}),
            "Accept": "application/json", "User-Agent": "orch-gateway/1",
            **({"Content-Type": "application/json"} if data else {})})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                status, raw = r.status, r.read()
        except urllib.error.HTTPError as e:
            status, raw = e.code, e.read()
        except OSError as e:
            return {"error": f"request failed: {e}"}
        s = raw.decode("utf-8", "replace")
        try:
            out = {"status": status, "json": json.loads(s)} if len(s) <= cap else None
        except ValueError:
            out = None
        return out or {"status": status, "text": s[:cap], **({"truncated": True, "total_chars": len(s)} if len(s) > cap else {})}

    async def api(kind: str, token_name: str, method: str, path: str, query: dict, body: dict) -> dict:
        method = method.strip().upper()
        if method not in ("GET", "POST", "PUT", "PATCH", "DELETE"):
            return {"error": f"bad method {method!r}"}
        if not path.startswith("/") or ".." in path or "://" in path or any(c in path for c in " \n\r?#"):
            return {"error": "path must start with / and hold no query string; pass query separately"}
        token = secret(token_name)
        if not token:
            return {"error": f"{token_name} is not set in {secrets_file}"}
        url = bases[kind] + path + ("?" + urlencode(query, doseq=True) if query else "")
        return await asyncio.to_thread(send, method, url, token, body)

    @mcp.tool()
    async def hetzner(method: str, path: str, query: dict = {}, body: dict = {}) -> dict:
        """Call the Hetzner Cloud API (https://api.hetzner.cloud/v1): e.g. GET /servers, GET /servers/{id}/metrics,
        POST /servers/{id}/actions/create_image, GET /firewalls, GET /volumes, GET /pricing. The token is added
        by the gateway. Deletions and the rebuild, rescue, power-off, console and password actions are refused
        (owner switch: cloud_allow_destructive)."""
        audit("hetzner", method=method, path=path)
        if not free and (method.strip().upper() == "DELETE" or HETZNER_REFUSED.search(path)):
            return {"error": "refused: destructive Hetzner calls are switched off (cloud_allow_destructive in the gateway settings)"}
        return await api("hetzner", "HETZNER_API_TOKEN", method, path, query, body)

    @mcp.tool()
    async def cloudflare(method: str, path: str, query: dict = {}, body: dict = {}, token: str = "auto") -> dict:
        """Call the Cloudflare API (https://api.cloudflare.com/client/v4): e.g. GET /zones,
        GET /zones/{zone_id}/dns_records, POST /zones/{zone_id}/dns_records, POST /zones/{zone_id}/purge_cache,
        GET /accounts/{account_id}/workers/scripts. `{account_id}` in the path is filled in. token: "account"
        (Workers, R2, KV, Pages, tunnels, zone list), "global" (the account key: DNS and every zone setting),
        "zone" (the zone token) or "auto" (global for /zones/<id>/..., else account). Deleting a whole zone is
        refused."""
        audit("cloudflare", method=method, path=path, token=token)
        if not free and method.strip().upper() == "DELETE" and CLOUDFLARE_REFUSED.match(path):
            return {"error": "refused: deleting a zone or account is switched off (cloud_allow_destructive in the gateway settings)"}
        path = path.replace("{account_id}", secret("CF_ACCOUNT_ID"))
        if token not in ("zone", "account", "global"):
            token = "account" if not re.match(r"^/zones/[^/]+/", path) else "global" if secret("CF_GLOBAL_KEY") else "zone"
        name = {"zone": "CF_ZONE_TOKEN", "global": "CF_GLOBAL_KEY"}.get(token, "CF_API_TOKEN")
        return await api("cloudflare", name, method, path, query, body)
