"""Set text in an edit control without using the clipboard or focus."""

import ctypes
import os
from ctypes import wintypes


class Win32:
    """Small user32 wrapper used by :func:`paste`."""

    def __init__(self):
        self.u = ctypes.WinDLL("user32", use_last_error=True)
        p = ctypes.c_void_p
        self.u.EnumWindows.argtypes = [ctypes.WINFUNCTYPE(wintypes.BOOL, p, ctypes.c_ssize_t), ctypes.c_ssize_t]
        self.u.EnumChildWindows.argtypes = [wintypes.HWND, ctypes.WINFUNCTYPE(wintypes.BOOL, p, ctypes.c_ssize_t), ctypes.c_ssize_t]
        self.u.IsWindowVisible.argtypes = [wintypes.HWND]
        self.u.IsWindowVisible.restype = wintypes.BOOL
        self.u.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
        self.u.GetWindowTextW.restype = ctypes.c_int
        self.u.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
        self.u.GetClassNameW.restype = ctypes.c_int
        self.u.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
        self.u.GetWindowThreadProcessId.restype = wintypes.DWORD
        self.u.GetGUIThreadInfo.argtypes = [wintypes.DWORD, ctypes.c_void_p]
        self.u.GetGUIThreadInfo.restype = wintypes.BOOL
        self.u.GetWindowLongW.argtypes = [wintypes.HWND, ctypes.c_int]
        self.u.GetWindowLongW.restype = ctypes.c_ssize_t
        self.u.SendMessageTimeoutW.argtypes = [wintypes.HWND, wintypes.UINT, ctypes.c_size_t,
                                                ctypes.c_ssize_t, wintypes.UINT, wintypes.UINT,
                                                ctypes.POINTER(ctypes.c_size_t)]
        self.u.SendMessageTimeoutW.restype = ctypes.c_ssize_t

    def windows(self):
        result = []
        @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, ctypes.c_ssize_t)
        def visit(hwnd, _):
            if self.u.IsWindowVisible(hwnd):
                title = self._text(self.u.GetWindowTextW, hwnd)
                if title:
                    result.append((hwnd, title))
            return True
        self.u.EnumWindows(visit, 0)
        return result

    def children(self, hwnd):
        result = []
        @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, ctypes.c_ssize_t)
        def visit(child, _):
            result.append((child, self._text(self.u.GetClassNameW, child)))
            return True
        self.u.EnumChildWindows(hwnd, visit, 0)
        return result

    @staticmethod
    def _text(fn, hwnd):
        buf = ctypes.create_unicode_buffer(32768)
        fn(hwnd, buf, len(buf))
        return buf.value

    def focus(self, hwnd):
        tid = self.u.GetWindowThreadProcessId(hwnd, None)
        class Info(ctypes.Structure):
            _fields_ = [("cbSize", wintypes.DWORD), ("flags", wintypes.DWORD),
                        ("hwndActive", wintypes.HWND), ("hwndFocus", wintypes.HWND),
                        ("hwndCapture", wintypes.HWND), ("hwndMenuOwner", wintypes.HWND),
                        ("hwndMoveSize", wintypes.HWND), ("hwndCaret", wintypes.HWND),
                        ("rcCaret", wintypes.RECT)]
        info = Info(ctypes.sizeof(Info))
        return info.hwndFocus if self.u.GetGUIThreadInfo(tid, ctypes.byref(info)) else 0

    def is_password(self, hwnd):
        return bool(self.u.GetWindowLongW(hwnd, -16) & 0x0020)

    def send_text(self, hwnd, text):
        out = ctypes.c_size_t()
        send = self.u.SendMessageTimeoutW
        first = send(hwnd, 0x00B1, 0, -1, 0x0002, 3000, ctypes.byref(out))
        buf = ctypes.create_unicode_buffer(text)         # stays alive until the call returns
        second = send(hwnd, 0x00C2, 0, ctypes.addressof(buf), 0x0002, 3000, ctypes.byref(out))
        return bool(first and second)


def paste(window: str, text: str, field: str, control: int = -1, api=None) -> dict:
    """Put text in the selected Windows edit control."""
    if not window or not window.strip():
        return {"error": "window title is required"}
    if field not in {"username", "password", "code"}:
        return {"error": "unknown field"}
    if api is None:
        if os.name != "nt":
            return {"error": "paste works on Windows nodes only"}
        api = Win32()
    matches = [(hwnd, title) for hwnd, title in api.windows() if window.casefold() in title.casefold()]
    if not matches:
        return {"error": "no window matches"}
    if len(matches) > 1:
        return {"error": "more than one window matches", "windows": [title for _, title in matches]}
    hwnd, title = matches[0]
    boxes = [(child, name) for child, name in api.children(hwnd) if "edit" in name.casefold()]
    if not boxes:
        return {"error": "no text box found in that window (this app's controls cannot be reached this way)"}
    candidates = [(child, name) for child, name in boxes if api.is_password(child) == (field == "password")]
    if field == "password" and not candidates:
        return {"error": "refused: that window has no password box"}
    if not candidates:
        return {"error": "that window has only a password box"}
    if control >= 0:
        if control >= len(candidates):
            return {"error": "control index out of range"}
        chosen = candidates[control]
    else:
        focused = api.focus(hwnd)
        focused_candidates = [box for box in candidates if box[0] == focused]
        if focused_candidates:
            chosen = focused_candidates[0]
        elif len(candidates) == 1:
            chosen = candidates[0]
        else:
            return {"error": "several text boxes; pass control (0-based)", "boxes": len(candidates)}
    try:
        accepted = api.send_text(chosen[0], text)
    except Exception:
        accepted = False
    if not accepted:
        return {"error": "the text box did not accept the text"}
    return {"ok": True, "window": title, "control": chosen[1]}
