"""winpaste: put a saved value into a text box of a desktop window, without the clipboard or keystrokes."""
import winpaste


class Fake:
    """Stands in for the Win32 calls. boxes: hwnd -> (class name, is password box)."""

    def __init__(self, wins, boxes, focus=0):
        self.wins, self.boxes, self._focus, self.sent = wins, boxes, focus, []

    def windows(self):
        return self.wins                                   # [(hwnd, title)]

    def children(self, hwnd):
        return [(h, c) for h, (c, _) in self.boxes.items()]

    def focus(self, hwnd):
        return self._focus

    def is_password(self, hwnd):
        return self.boxes[hwnd][1]

    def send_text(self, hwnd, text):
        self.sent.append((hwnd, text))
        return True


WINS = [(1, "Acme VPN - Sign in"), (2, "Notes")]
BOXES = {10: ("Edit", False), 11: ("Edit", True), 12: ("Button", False)}
SECRET = "hunter2-very-secret"


def test_password_goes_to_the_only_password_box():
    api = Fake(WINS, BOXES)
    res = winpaste.paste("acme vpn", SECRET, "password", api=api)
    assert res == {"ok": True, "window": "Acme VPN - Sign in", "control": "Edit"}
    assert api.sent == [(11, SECRET)]


def test_username_goes_to_the_only_plain_box():
    api = Fake(WINS, BOXES)
    assert winpaste.paste("Acme", "alex", "username", api=api)["ok"] is True
    assert api.sent == [(10, "alex")]


def test_password_is_refused_without_a_password_box():
    api = Fake(WINS, {10: ("Edit", False)}, focus=10)
    res = winpaste.paste("Acme", SECRET, "password", api=api)
    assert res["error"].startswith("refused") and api.sent == []
    assert SECRET not in str(res)


def test_password_is_refused_into_a_plain_box_by_index():
    api = Fake(WINS, {10: ("Edit", False), 11: ("Edit", False)})
    res = winpaste.paste("Acme", SECRET, "password", control=0, api=api)
    assert "error" in res and api.sent == []


def test_focused_box_wins_when_there_are_several():
    boxes = {10: ("Edit", False), 13: ("RICHEDIT50W", False)}
    api = Fake(WINS, boxes, focus=13)
    assert winpaste.paste("Acme", "alex", "username", api=api)["control"] == "RICHEDIT50W"
    assert api.sent == [(13, "alex")]


def test_several_boxes_and_no_focus_asks_for_an_index():
    boxes = {10: ("Edit", False), 13: ("Edit", False)}
    api = Fake(WINS, boxes)
    res = winpaste.paste("Acme", "alex", "username", api=api)
    assert "error" in res and res["boxes"] == 2 and api.sent == []
    assert winpaste.paste("Acme", "alex", "username", control=1, api=api)["ok"] is True
    assert api.sent == [(13, "alex")]


def test_no_window_and_two_windows_are_errors():
    api = Fake(WINS + [(3, "Acme VPN - Settings")], BOXES)
    assert "error" in winpaste.paste("nothing here", "x", "username", api=api)
    res = winpaste.paste("acme", "x", "username", api=api)
    assert "error" in res and sorted(res["windows"]) == ["Acme VPN - Settings", "Acme VPN - Sign in"]
    assert api.sent == []


def test_empty_window_name_and_unknown_field_are_refused():
    api = Fake(WINS, BOXES)
    assert "error" in winpaste.paste("", "x", "username", api=api)
    assert "error" in winpaste.paste("Acme", "x", "notes", api=api)
    assert api.sent == []


def test_app_without_reachable_boxes_says_so():
    api = Fake(WINS, {12: ("Button", False)})
    res = winpaste.paste("Acme", "alex", "username", api=api)
    assert "error" in res and "text box" in res["error"]
