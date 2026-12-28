"""It reduces a sign-up email to its verification codes and confirmation links, so a
caller never gets the message body."""

import email
import email.policy
import html
import asyncio
import imaplib
import re
import time
from datetime import timezone
from pathlib import Path
from email.utils import parseaddr
from email.utils import parsedate_to_datetime


_WORDS = re.compile(
    r"\b(?:code|verification|verify|confirm|one-time|otp|passcode|pin|security)\b",
    re.IGNORECASE,
)
_URL = re.compile(r"https://[^\s<>]+", re.IGNORECASE)
_HREF = re.compile(r"href\s*=\s*([\"'])(.*?)\1", re.IGNORECASE | re.DOTALL)
_ANCHOR = re.compile(r"<a\b[^>]*>(.*?)</a\s*>", re.IGNORECASE | re.DOTALL)
_TAG = re.compile(r"<[^>]+>")
_TRAILING = ".,;:)>]\"'"
_INCLUDE = re.compile(
    r"verify|verif|confirm|activate|activation|validate|magic|signup|sign-up|"
    r"register|token|auth|welcome|complete",
    re.IGNORECASE,
)
_EXCLUDE = re.compile(r"unsubscribe|preferences|privacy|terms|help|support", re.IGNORECASE)


def _plain_text(part):
    value = part.get_content()
    return value if isinstance(value, str) else ""


def _html_text(value, blank_anchors=False):
    value = re.sub(r"<script\b[^>]*>.*?</script\b[^>]*>", " ", value, flags=re.I | re.S)
    value = re.sub(r"<style\b[^>]*>.*?</style\b[^>]*>", " ", value, flags=re.I | re.S)
    if blank_anchors:
        value = _ANCHOR.sub(" ", value)
    return html.unescape(_TAG.sub(" ", value))


def _parts(message):
    plain = []
    html_parts = []
    for part in message.walk():
        if part.is_multipart():
            continue
        content_type = part.get_content_type()
        if content_type == "text/plain":
            plain.append(_plain_text(part))
        elif content_type == "text/html":
            value = part.get_content()
            if isinstance(value, str):
                html_parts.append(value)
    return plain, html_parts


def _link_values(plain_parts, html_parts):
    candidates = []
    for value in plain_parts:
        candidates.extend((match.group(0), "") for match in _URL.finditer(value))
    for value in html_parts:
        for match in _HREF.finditer(value):
            address = html.unescape(match.group(2))
            text = ""
            for anchor in _ANCHOR.finditer(value):
                if anchor.start() <= match.start() <= anchor.end():
                    text = _html_text(anchor.group(1))
                    break
            candidates.append((address, text))

    links = []
    for address, text in candidates:
        address = address.rstrip(_TRAILING)
        if not address.lower().startswith("https://"):
            continue
        searchable = f"{address} {text}"
        if not _INCLUDE.search(searchable) or _EXCLUDE.search(searchable):
            continue
        if address not in links:
            links.append(address[:2000])
        if len(links) == 5:
            break
    return links


def _keyword_lines(value):
    lines = value.splitlines() or [value]
    return [
        bool(_WORDS.search(line) or (index and _WORDS.search(lines[index - 1])))
        for index, line in enumerate(lines)
    ]


def _codes(value, excluded_spans=()):
    numeric = re.compile(r"(?<!\d)(?:\d{4,8}|\d{3}(?:-| )\d{3})(?!\d)")
    alpha = re.compile(
        r"(?<![A-Z0-9])(?=[A-Z0-9]{6,10}(?![A-Z0-9]))(?=[A-Z]*\d)"
        r"[A-Z0-9]{6,10}(?![A-Z0-9])"
    )
    matches = list(numeric.finditer(value)) + list(alpha.finditer(value))
    matches.sort(key=lambda match: match.start())
    allowed = _keyword_lines(value)
    result = []
    for match in matches:
        if any(start <= match.start() < end for start, end in excluded_spans):
            continue
        line = value.count("\n", 0, match.start())
        if line >= len(allowed) or not allowed[line]:
            continue
        code = match.group(0).replace("-", "").replace(" ", "")
        context = value[max(0, match.start() - 30):match.end() + 30]
        if re.search(
            r"(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|"
            r"jul(?:y)?|aug(?:ust)?|sep(?:tember)?|oct(?:ober)?|nov(?:ember)?|"
            r"dec(?:ember)?)[^\n\d]{0,8}(?:19|20)\d{2}|©\s*(?:19|20)\d{2}",
            context,
            re.IGNORECASE,
        ):
            continue
        if code not in result:
            result.append(code)
        if len(result) == 5:
            break
    return result


def pick(raw: bytes) -> dict:
    """Return sender, subject, verification codes, and confirmation links."""
    empty = {"from": "", "subject": "", "codes": [], "links": []}
    try:
        message = email.message_from_bytes(raw, policy=email.policy.default)
        if not message.keys() and any(byte > 127 for byte in raw):
            return empty
        sender = parseaddr(str(message.get("from", "")))[1].lower()
        subject = " ".join(str(message.get("subject", "")).split())[:200]
        plain_parts, html_parts = _parts(message)
        search = "\n".join(plain_parts) if plain_parts else _html_text("\n".join(html_parts), True)
        spans = [(match.start(), match.end()) for match in _URL.finditer(search)]
        codes = _codes(search, spans)
        if not codes and _WORDS.search(subject):
            codes = _codes(subject)
        return {
            "from": sender,
            "subject": subject,
            "codes": codes[:5],
            "links": _link_values(plain_parts, html_parts),
        }
    except Exception:
        return empty


def recent(cfg: dict, since_minutes: int = 15, now: float | None = None, imap=None) -> list[dict]:
    """Return recent sign-up messages, newest first, without their bodies."""
    since_minutes = max(1, min(120, int(since_minutes)))
    required = ("signup_mail_host", "signup_mail_user", "signup_mail_password_file")
    if any(not cfg.get(key) for key in required):
        raise ValueError("the sign-up mailbox is not set up (signup_mail_* in the gateway settings)")
    now = time.time() if now is None else now
    cutoff = now - since_minutes * 60
    mailbox = None
    try:
        password = Path(cfg["signup_mail_password_file"]).read_text(encoding="utf-8").splitlines()[0]
        imap_factory = imap or imaplib.IMAP4_SSL
        mailbox = imap_factory(cfg["signup_mail_host"], int(cfg.get("signup_mail_port", 993)), timeout=20)
        mailbox.login(cfg["signup_mail_user"], password)
        mailbox.select(cfg.get("signup_mail_folder", "INBOX"), readonly=True)
        search_date = time.strftime("%d-%b-%Y", time.gmtime(cutoff))
        status, data = mailbox.search(None, "SINCE", search_date)
        if status != "OK":
            raise RuntimeError("search failed")
        numbers = data[0].split()[-30:]
        results = []
        for number in reversed(numbers):
            status, fetched = mailbox.fetch(number, "(RFC822)")
            if status != "OK":
                continue
            raw = next((item[1] for item in fetched if isinstance(item, tuple) and len(item) > 1), None)
            if not isinstance(raw, bytes):
                continue
            message = email.message_from_bytes(raw, policy=email.policy.default)
            try:
                arrived = parsedate_to_datetime(str(message.get("Date", "")))
                if arrived.tzinfo is None:
                    arrived = arrived.replace(tzinfo=timezone.utc)
                arrived_at = arrived.timestamp()
            except (TypeError, ValueError, OverflowError):
                continue
            if arrived_at < cutoff:
                continue
            result = pick(raw)
            result["minutes_ago"] = int(max(0, (now - arrived_at) // 60))
            results.append(result)
            if len(results) == 10:
                break
        return results
    except ValueError:
        raise
    except Exception as error:
        raise RuntimeError("mailbox: " + type(error).__name__) from error
    finally:
        if mailbox is not None:
            try:
                mailbox.logout()
            except Exception:
                pass


def register(mcp, cfg: dict, audit):
    @mcp.tool()
    async def signup_mail(since_minutes: int = 15) -> dict:
        """Verification codes and confirmation links from mail that reached the sign-up mailbox in the last
        since_minutes (1 to 120). Returns sender, subject, codes and links only, never a message body."""
        try:
            messages = await asyncio.to_thread(recent, cfg, since_minutes)
        except (ValueError, RuntimeError) as error:
            return {"error": str(error)}
        audit("signup_mail", since_minutes=since_minutes, found=len(messages))
        result = {"messages": messages}
        if cfg.get("signup_mail_address"):      # the address to give a sign-up form; set per instance
            result["address"] = cfg["signup_mail_address"]
        return result
