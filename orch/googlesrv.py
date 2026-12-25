#!/usr/bin/env python3
"""Google tools for the orch gateway: Gmail, Calendar and Drive, behind the same single endpoint and wall as
everything else. The gateway holds the refresh token and mints short-lived access tokens itself; the caller
never sees a credential.

Settings in /etc/orch/config.json: secrets_file "/etc/orch/secrets.env"
(GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, GOOGLE_REFRESH_TOKEN), google_allow_write false (true lifts the refusals
on send / create / change / trash), max_return_chars.

Set the three secrets once with:  python3 google_auth.py   (device flow, approve on a phone).
"""
import asyncio, base64, json, time, urllib.error, urllib.parse, urllib.request
from email.message import EmailMessage
from pathlib import Path

TOKEN_URL = "https://oauth2.googleapis.com/token"
BASES = {
    "gmail": "https://gmail.googleapis.com/gmail/v1",
    "calendar": "https://www.googleapis.com/calendar/v3",
    "drive": "https://www.googleapis.com/drive/v3",
}
WRITE_METHODS = {"POST", "PUT", "PATCH", "DELETE"}


def register(mcp, cfg: dict, audit):
    secrets_file = Path(cfg.get("secrets_file", "/etc/orch/secrets.env"))
    cap = int(cfg.get("max_return_chars", 20000))
    allow_write = bool(cfg.get("google_allow_write", False))
    tok = {"access": "", "exp": 0.0}

    def secret(name: str) -> str:
        try:
            for line in secrets_file.read_text(encoding="utf-8").splitlines():
                k, sep, v = line.partition("=")
                if sep and k.strip() == name:
                    return v.strip().strip("'\"")
        except OSError:
            pass
        return ""

    def configured() -> bool:
        return bool(secret("GOOGLE_CLIENT_ID") and secret("GOOGLE_CLIENT_SECRET") and secret("GOOGLE_REFRESH_TOKEN"))

    def access_token() -> str:
        if tok["access"] and tok["exp"] - 60 > time.time():
            return tok["access"]
        data = urllib.parse.urlencode({
            "client_id": secret("GOOGLE_CLIENT_ID"), "client_secret": secret("GOOGLE_CLIENT_SECRET"),
            "refresh_token": secret("GOOGLE_REFRESH_TOKEN"), "grant_type": "refresh_token"}).encode()
        req = urllib.request.Request(TOKEN_URL, data=data,
                                     headers={"Content-Type": "application/x-www-form-urlencoded"})
        with urllib.request.urlopen(req, timeout=30) as r:
            j = json.loads(r.read())
        tok["access"] = j["access_token"]
        tok["exp"] = time.time() + int(j.get("expires_in", 3600))
        return tok["access"]

    def call(service: str, method: str, path: str, query: dict, body, media: bool) -> dict:
        url = BASES[service] + path + ("?" + urllib.parse.urlencode(query, doseq=True) if query else "")
        headers = {"Authorization": f"Bearer {access_token()}", "Accept": "application/json",
                   "User-Agent": "orch-gateway/1"}
        data = None
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                status, raw = r.status, r.read()
        except urllib.error.HTTPError as e:
            status, raw = e.code, e.read()
        except OSError as e:
            return {"error": f"request failed: {e}"}
        s = raw.decode("utf-8", "replace")
        if media:
            return {"status": status, "text": s[:cap],
                    **({"truncated": True, "total_chars": len(s)} if len(s) > cap else {})}
        try:
            out = {"status": status, "json": json.loads(s)} if len(s) <= cap else None
        except ValueError:
            out = None
        return out or {"status": status, "text": s[:cap],
                       **({"truncated": True, "total_chars": len(s)} if len(s) > cap else {})}

    async def api(service: str, method: str, path: str, query: dict = None, body=None, media: bool = False) -> dict:
        method = method.strip().upper()
        if not configured():
            return {"error": "google not configured",
                    "how": "owner: run  python3 google_auth.py  in the gateway's folder once (device flow, approve on a phone)"}
        if method in WRITE_METHODS and not allow_write:
            return {"error": "refused: Google writes (send, create, change, trash) are switched off "
                             "(google_allow_write in the gateway settings)"}
        try:
            return await asyncio.to_thread(call, service, method, path, query or {}, body, media)
        except urllib.error.HTTPError as e:
            return {"error": f"token refresh failed: {e}"}
        except Exception as e:
            return {"error": f"google call failed: {type(e).__name__}: {str(e)[:200]}"}

    @mcp.tool()
    async def google_status() -> dict:
        """Whether Google (Gmail, Calendar, Drive) is wired up on this gateway, and whether writes are allowed.
        If not configured, the owner runs google_auth.py once (device flow, approve on a phone)."""
        audit("google_status")
        return {"configured": configured(), "writes_allowed": allow_write, "services": sorted(BASES),
                "enroll": "owner runs: python3 google_auth.py in the gateway's folder"}

    @mcp.tool()
    async def google_api(service: str, method: str, path: str, query: dict = {}, body: dict = {}) -> dict:
        """Call a Google REST API directly (full reach). service: "gmail" (base /gmail/v1, e.g. /users/me/messages),
        "calendar" (base /calendar/v3, e.g. /users/me/calendarList, /calendars/{id}/events), "drive"
        (base /drive/v3, e.g. /files). path starts with / and is appended to that service's base; pass query
        parameters in `query`, not in the path. The gateway adds the access token. Writes (POST/PUT/PATCH/DELETE)
        need google_allow_write."""
        audit("google_api", service=service, method=method, path=path)
        if service not in BASES:
            return {"error": f"service must be one of {sorted(BASES)}"}
        if not path.startswith("/") or ".." in path or "://" in path or any(c in path for c in " \n\r#"):
            return {"error": "path must start with / and hold no query string; pass query separately"}
        return await api(service, method, path, query, body or None)

    @mcp.tool()
    async def gmail_search(query: str = "", max_results: int = 20) -> dict:
        """Search the owner's Gmail with Gmail search syntax (e.g. 'from:foo@x.com is:unread newer_than:7d').
        Returns message ids and thread ids; use gmail_get for a message's content."""
        audit("gmail_search", query=query)
        return await api("gmail", "GET", "/users/me/messages",
                         {"q": query, "maxResults": max(1, min(int(max_results), 100))})

    @mcp.tool()
    async def gmail_get(message_id: str, format: str = "full") -> dict:
        """One Gmail message by id. format: "full" (headers + body), "metadata" (headers only) or "minimal"."""
        audit("gmail_get", message_id=message_id)
        return await api("gmail", "GET", f"/users/me/messages/{urllib.parse.quote(message_id)}", {"format": format})

    @mcp.tool()
    async def gmail_send(to: str, subject: str, body: str, cc: str = "", bcc: str = "") -> dict:
        """Send an email as the owner. to/cc/bcc are comma-separated addresses. Needs google_allow_write."""
        audit("gmail_send", to=to, subject=subject)
        msg = EmailMessage()
        msg["To"], msg["Subject"] = to, subject
        if cc:
            msg["Cc"] = cc
        if bcc:
            msg["Bcc"] = bcc
        msg.set_content(body)
        raw = base64.urlsafe_b64encode(msg.as_bytes()).decode()
        return await api("gmail", "POST", "/users/me/messages/send", body={"raw": raw})

    @mcp.tool()
    async def calendar_list() -> dict:
        """The owner's calendars (id, summary, access role)."""
        audit("calendar_list")
        return await api("calendar", "GET", "/users/me/calendarList",
                         {"fields": "items(id,summary,primary,accessRole)"})

    @mcp.tool()
    async def calendar_events(calendar_id: str = "primary", time_min: str = "", time_max: str = "",
                              query: str = "", max_results: int = 20) -> dict:
        """Events in a calendar. time_min/time_max are RFC3339 (e.g. 2026-12-07T00:00:00Z). query filters by text."""
        audit("calendar_events", calendar_id=calendar_id)
        q = {"maxResults": max(1, min(int(max_results), 100)), "singleEvents": "true", "orderBy": "startTime"}
        if time_min:
            q["timeMin"] = time_min
        if time_max:
            q["timeMax"] = time_max
        if query:
            q["q"] = query
        return await api("calendar", "GET", f"/calendars/{urllib.parse.quote(calendar_id)}/events", q)

    @mcp.tool()
    async def calendar_create(summary: str, start: str, end: str, calendar_id: str = "primary",
                              description: str = "", location: str = "", attendees: list = []) -> dict:
        """Create a calendar event. start/end are RFC3339 datetimes (2026-12-08T15:00:00Z) or all-day dates
        (2026-12-08). Needs google_allow_write."""
        audit("calendar_create", calendar_id=calendar_id, summary=summary)
        def when(v):
            return {"date": v} if len(v) == 10 else {"dateTime": v}
        body = {"summary": summary, "start": when(start), "end": when(end)}
        if description:
            body["description"] = description
        if location:
            body["location"] = location
        if attendees:
            body["attendees"] = [{"email": a} for a in attendees]
        return await api("calendar", "POST", f"/calendars/{urllib.parse.quote(calendar_id)}/events", body=body)

    @mcp.tool()
    async def drive_search(query: str = "", max_results: int = 20) -> dict:
        """Search Drive. query is a Drive query (e.g. "name contains 'report'", "mimeType='application/pdf'");
        empty lists the most recently modified files."""
        audit("drive_search", query=query)
        q = {"pageSize": max(1, min(int(max_results), 100)), "orderBy": "modifiedTime desc",
             "fields": "files(id,name,mimeType,modifiedTime,size,owners(emailAddress),webViewLink)"}
        if query:
            q["q"] = query
        return await api("drive", "GET", "/files", q)

    @mcp.tool()
    async def drive_get(file_id: str, as_text: bool = False) -> dict:
        """Drive file metadata; with as_text=True also the file's text (Google Docs/Sheets/Slides are exported,
        other text files are read raw)."""
        audit("drive_get", file_id=file_id, as_text=as_text)
        meta = await api("drive", "GET", f"/files/{urllib.parse.quote(file_id)}",
                         {"fields": "id,name,mimeType,size,modifiedTime,webViewLink"})
        if not as_text or "json" not in meta:
            return meta
        mime = meta["json"].get("mimeType", "")
        if mime.startswith("application/vnd.google-apps."):
            exp = {"document": "text/plain", "spreadsheet": "text/csv",
                   "presentation": "text/plain"}.get(mime.rsplit(".", 1)[-1], "text/plain")
            content = await api("drive", "GET", f"/files/{urllib.parse.quote(file_id)}/export",
                                {"mimeType": exp}, media=True)
        else:
            content = await api("drive", "GET", f"/files/{urllib.parse.quote(file_id)}", {"alt": "media"}, media=True)
        return {"metadata": meta["json"], "content": content}
