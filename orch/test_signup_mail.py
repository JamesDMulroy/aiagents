import asyncio
import imaplib
from datetime import datetime, timezone
from email.message import EmailMessage

import signup_mail
from signup_mail import pick


def message(*, sender="sender@example.com", subject="", plain=None, html=None):
    msg = EmailMessage()
    msg["From"] = sender
    msg["Subject"] = subject
    if plain is not None and html is not None:
        msg.set_content(plain)
        msg.add_alternative(html, subtype="html")
    elif html is not None:
        msg.set_content(html, subtype="html")
    else:
        msg.set_content(plain or "")
    return bytes(msg)


def test_plain_verification_code():
    result = pick(message(plain="Your verification code is 482913"))
    assert result["codes"] == ["482913"]


def test_html_links_keep_verify_and_drop_unsubscribe():
    raw = message(
        html=(
            '<a href="https://app.example.com/verify?token=abc">Confirm your email</a>'
            '<a href="https://example.com/unsubscribe">unsubscribe</a>'
        )
    )
    result = pick(raw)
    assert result["links"] == ["https://app.example.com/verify?token=abc"]


def test_grouped_digits_and_letter_digit_code():
    assert pick(message(plain="Use code 123-456 to sign in"))["codes"] == ["123456"]
    assert pick(message(plain="Your code: AB12CD9"))["codes"] == ["AB12CD9"]


def test_year_near_copyright_is_not_a_code():
    result = pick(message(plain="© 2026 Example Inc, 1600 Main Street"))
    assert result["codes"] == []


def test_subject_code_is_found_with_empty_body():
    result = pick(message(subject="Your Example code is 9911", plain=""))
    assert result["codes"] == ["9911"]


def test_sender_is_lowercase_address_only():
    result = pick(message(sender="Example Team <NoReply@Example.com>"))
    assert result["from"] == "noreply@example.com"


def test_unparseable_bytes_return_empty_result():
    assert pick(b"\xff\xfe garbage") == {
        "from": "",
        "subject": "",
        "codes": [],
        "links": [],
    }


def test_http_confirm_link_is_omitted():
    result = pick(message(plain="Confirm here: http://example.com/confirm"))
    assert result["links"] == []


class FakeIMAP:
    messages = {}
    calls = []
    fetch_error = None

    def __init__(self, host, port, timeout=None):
        self.calls.append(("init", host, port, timeout))

    def login(self, user, password):
        self.calls.append(("login", user, password))
        return "OK", []

    def select(self, folder, readonly=False):
        self.calls.append(("select", folder, readonly))
        return "OK", [b"3"]

    def search(self, charset, *criteria):
        self.calls.append(("search", charset, *criteria))
        numbers = b" ".join(str(number).encode() for number in sorted(self.messages))
        return "OK", [numbers]

    def fetch(self, number, query):
        self.calls.append(("fetch", number, query))
        if self.fetch_error:
            raise self.fetch_error
        raw = self.messages[int(number)]
        return "OK", [(b"1 (RFC822", raw), b")"]

    def logout(self):
        self.calls.append(("logout",))
        return "OK", []


def configured(tmp_path):
    password = tmp_path / "password"
    password.write_text("secret\n", encoding="utf-8")
    return {
        "signup_mail_host": "mail.example",
        "signup_mail_user": "user@example.com",
        "signup_mail_password_file": str(password),
    }


def dated_message(date, plain="Your verification code is 482913"):
    parsed = EmailMessage()
    parsed["Date"] = date
    parsed.set_content(plain)
    return bytes(parsed)


def test_recent_filters_old_message_and_returns_code(tmp_path):
    now = datetime(2026, 12, 17, 20, 0, tzinfo=timezone.utc).timestamp()
    FakeIMAP.calls = []
    FakeIMAP.fetch_error = None
    FakeIMAP.messages = {
        1: dated_message("Wed, 17 Dec 2026 19:55:00 +0000"),
        2: dated_message("Wed, 17 Dec 2026 19:00:00 +0000", "old code 123456"),
    }
    result = signup_mail.recent(configured(tmp_path), now=now, imap=FakeIMAP)
    assert len(result) == 1
    assert result[0]["codes"] == ["482913"]
    assert result[0]["minutes_ago"] == 5
    assert ("search", None, "SINCE", "17-Dec-2026") in FakeIMAP.calls


def test_recent_selects_readonly_and_logs_out_on_fetch_failure(tmp_path):
    FakeIMAP.calls = []
    FakeIMAP.messages = {1: dated_message("Wed, 17 Dec 2026 19:55:00 +0000")}
    FakeIMAP.fetch_error = RuntimeError("fetch")
    try:
        signup_mail.recent(configured(tmp_path), now= datetime.now(timezone.utc).timestamp(), imap=FakeIMAP)
    except RuntimeError as error:
        assert str(error) == "mailbox: RuntimeError"
    else:
        assert False
    assert ("select", "INBOX", True) in FakeIMAP.calls
    assert ("logout",) in FakeIMAP.calls
    FakeIMAP.fetch_error = None


def test_recent_login_failure_does_not_leak_credentials(tmp_path):
    class BadLogin(FakeIMAP):
        def login(self, user, password):
            raise imaplib.IMAP4.error("bad pw hunter2")

    try:
        signup_mail.recent(configured(tmp_path), imap=BadLogin)
    except RuntimeError as error:
        assert "hunter2" not in str(error)
        assert "user@example.com" not in str(error)
    else:
        assert False


def test_recent_missing_settings(tmp_path):
    try:
        signup_mail.recent({}, imap=FakeIMAP)
    except ValueError as error:
        assert "sign-up mailbox is not set up" in str(error)
    else:
        assert False


def test_register_tool_returns_messages_and_audits(monkeypatch):
    tools = []
    audits = []

    class MCP:
        def tool(self):
            return lambda function: tools.append(function) or function

    def fake_recent(cfg, since_minutes):
        return [{"codes": ["482913"], "links": [], "minutes_ago": 1}]

    monkeypatch.setattr(signup_mail, "recent", fake_recent)
    signup_mail.register(MCP(), {"ok": True}, lambda name, **data: audits.append((name, data)))
    result = asyncio.run(tools[0](15))
    assert result["messages"][0]["codes"] == ["482913"]
    assert audits == [("signup_mail", {"since_minutes": 15, "found": 1})]


def test_register_tool_reports_configuration_error(monkeypatch):
    tools = []

    class MCP:
        def tool(self):
            return lambda function: tools.append(function) or function

    def missing_recent(cfg, since_minutes):
        raise ValueError("missing")

    monkeypatch.setattr(signup_mail, "recent", missing_recent)
    signup_mail.register(MCP(), {}, lambda *args, **kwargs: None)
    assert asyncio.run(tools[0]()) == {"error": "missing"}
