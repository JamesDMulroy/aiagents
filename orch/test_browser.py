"""Tests for browser.py: start a hidden headless browser for the fill tool when none is listening."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import browser


class FakeProc:
    pid = 4242


def test_command_has_the_safe_flags(tmp_path):
    cmd = browser.command("C:/x/msedge.exe", 9333, str(tmp_path))
    assert cmd[0] == "C:/x/msedge.exe"
    assert "--headless=new" in cmd
    assert "--remote-debugging-port=9333" in cmd
    assert "--remote-debugging-address=127.0.0.1" in cmd      # never listen on the network
    assert "--user-data-dir=" + str(tmp_path) in cmd
    assert "--no-first-run" in cmd


def test_ensure_does_nothing_when_already_up(tmp_path):
    calls = []
    res = browser.ensure(9333, str(tmp_path), exe="x", probe=lambda port: True,
                         launch=lambda cmd: calls.append(cmd) or FakeProc())
    assert res == {"up": True, "started": False}
    assert calls == []


def test_ensure_starts_and_waits(tmp_path):
    state = {"n": 0}

    def probe(port):
        state["n"] += 1
        return state["n"] >= 3            # down, down, then up

    calls = []
    res = browser.ensure(9333, str(tmp_path), exe="x", probe=probe,
                         launch=lambda cmd: calls.append(cmd) or FakeProc(), wait=5, pause=0)
    assert res == {"up": True, "started": True, "pid": 4242}
    assert len(calls) == 1 and calls[0][0] == "x"


def test_ensure_reports_no_browser(tmp_path):
    res = browser.ensure(9333, str(tmp_path), exe="", probe=lambda port: False,
                         launch=lambda cmd: FakeProc(), find=lambda: "")
    assert res["up"] is False and "no browser" in res["error"]


def test_ensure_reports_timeout(tmp_path):
    res = browser.ensure(9333, str(tmp_path), exe="x", probe=lambda port: False,
                         launch=lambda cmd: FakeProc(), wait=0.05, pause=0)
    assert res["up"] is False and res["started"] is True and res["pid"] == 4242 and "error" in res


def test_find_returns_existing_path_or_empty():
    p = browser.find()
    assert p == "" or os.path.isfile(p)
