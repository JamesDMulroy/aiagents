"""Submit one prompt to an exact live ConPTY process without changing focus.

Used only by explicitly targeted AI PowerShell jobs. The process creation time
is captured at scheduling time so Windows PID reuse cannot redirect a prompt.
"""
import argparse
import base64
import ctypes
import json
import sys
import time
from ctypes import wintypes
from datetime import datetime, timezone
from pathlib import Path

kernel = ctypes.WinDLL("kernel32", use_last_error=True)


class FILETIME(ctypes.Structure):
    _fields_ = [("low", wintypes.DWORD), ("high", wintypes.DWORD)]


class KeyEvent(ctypes.Structure):
    _fields_ = [("down", wintypes.BOOL), ("repeat", wintypes.WORD),
                ("vk", wintypes.WORD), ("scan", wintypes.WORD),
                ("char", wintypes.WCHAR), ("control", wintypes.DWORD)]


class Event(ctypes.Union):
    _fields_ = [("key", KeyEvent), ("padding", ctypes.c_byte * 16)]


class InputRecord(ctypes.Structure):
    _fields_ = [("type", wintypes.WORD), ("event", Event)]


kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
kernel.OpenProcess.restype = wintypes.HANDLE
kernel.GetProcessTimes.argtypes = [wintypes.HANDLE, ctypes.POINTER(FILETIME),
                                   ctypes.POINTER(FILETIME), ctypes.POINTER(FILETIME),
                                   ctypes.POINTER(FILETIME)]
kernel.GetProcessTimes.restype = wintypes.BOOL
kernel.CloseHandle.argtypes = [wintypes.HANDLE]
kernel.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
kernel.GetExitCodeProcess.restype = wintypes.BOOL
kernel.QueryFullProcessImageNameW.argtypes = [wintypes.HANDLE, wintypes.DWORD,
                                              wintypes.LPWSTR, ctypes.POINTER(wintypes.DWORD)]
kernel.QueryFullProcessImageNameW.restype = wintypes.BOOL
STILL_ACTIVE = 259
kernel.AttachConsole.argtypes = [wintypes.DWORD]
kernel.AttachConsole.restype = wintypes.BOOL
kernel.FreeConsole.restype = wintypes.BOOL
kernel.CreateFileW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD,
                               wintypes.LPVOID, wintypes.DWORD, wintypes.DWORD,
                               wintypes.HANDLE]
kernel.CreateFileW.restype = wintypes.HANDLE
kernel.WriteConsoleInputW.argtypes = [wintypes.HANDLE, ctypes.POINTER(InputRecord),
                                      wintypes.DWORD, ctypes.POINTER(wintypes.DWORD)]
kernel.WriteConsoleInputW.restype = wintypes.BOOL


class UniqueProcess(ctypes.Structure):
    _fields_ = [("pid", wintypes.DWORD), ("start", FILETIME)]


class ProcessInfo(ctypes.Structure):
    _fields_ = [("process", UniqueProcess), ("app", wintypes.WCHAR * 256),
                ("service", wintypes.WCHAR * 64), ("app_type", wintypes.DWORD),
                ("status", wintypes.ULONG), ("session", wintypes.DWORD),
                ("restartable", wintypes.BOOL)]


def lock_owners(path):
    """Ask Windows which PIDs hold this exact session lock; never stop them."""
    rm = ctypes.WinDLL("rstrtmgr.dll")
    session = wintypes.DWORD()
    key = ctypes.create_unicode_buffer(33)
    status = rm.RmStartSession(ctypes.byref(session), 0, key)
    if status:
        raise OSError(status, "RmStartSession failed")
    try:
        names = (wintypes.LPCWSTR * 1)(str(path))
        status = rm.RmRegisterResources(session, 1, names, 0, None, 0, None)
        if status:
            raise OSError(status, "RmRegisterResources failed")
        needed, count, reboot = wintypes.UINT(), wintypes.UINT(), wintypes.DWORD()
        status = rm.RmGetList(session, ctypes.byref(needed), ctypes.byref(count),
                              None, ctypes.byref(reboot))
        if status not in (0, 234):
            raise OSError(status, "RmGetList size failed")
        apps = (ProcessInfo * max(needed.value, 1))()
        count.value = len(apps)
        status = rm.RmGetList(session, ctypes.byref(needed), ctypes.byref(count),
                              apps, ctypes.byref(reboot))
        if status:
            raise OSError(status, "RmGetList failed")
        return {app.process.pid for app in apps[:count.value]}
    finally:
        rm.RmEndSession(session)


def latest_turn_state(path):
    """Scan backward until the latest task boundary, without a row/byte cap."""
    with open(path, "rb") as stream:
        stream.seek(0, 2)
        position = stream.tell()
        remainder = b""
        while position:
            size = min(65536, position)
            position -= size
            stream.seek(position)
            lines = (stream.read(size) + remainder).split(b"\n")
            remainder = lines[0]
            for line in reversed(lines[1:]):
                try:
                    record = json.loads(line)
                except (ValueError, UnicodeDecodeError):
                    continue
                if record.get("type") == "event_msg":
                    kind = record.get("payload", {}).get("type")
                    if kind == "task_started":
                        return "busy", record.get("timestamp")
                    if kind == "task_complete":
                        return "idle", record.get("timestamp")
        if remainder:
            try:
                record = json.loads(remainder)
                if record.get("type") == "event_msg":
                    kind = record.get("payload", {}).get("type")
                    if kind in ("task_started", "task_complete"):
                        return ("busy" if kind == "task_started" else "idle"), record.get("timestamp")
            except (ValueError, UnicodeDecodeError):
                pass
    raise RuntimeError("no Codex task state found; refusing to guess submit key")


def already_queued(log, pid, task_started):
    if not log.exists() or not task_started:
        return False
    started = datetime.fromisoformat(task_started.replace("Z", "+00:00"))
    with log.open(encoding="utf-8") as stream:
        for line in stream:
            try:
                record = json.loads(line)
                when = datetime.fromisoformat(record["at"])
            except (ValueError, KeyError):
                continue
            if (record.get("pid") == pid and record.get("ok") and
                    record.get("submit") == "tab" and not record.get("skipped") and
                    when >= started):
                return True
    return False


def open_process(pid):
    """Open a handle the caller keeps until injection ends: it pins the PID."""
    handle = kernel.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not handle:
        raise OSError(ctypes.get_last_error(), "OpenProcess failed")
    return handle


def creation_filetime(handle):
    created, exited, kernel_time, user_time = (FILETIME() for _ in range(4))
    if not kernel.GetProcessTimes(handle, ctypes.byref(created), ctypes.byref(exited),
                                  ctypes.byref(kernel_time), ctypes.byref(user_time)):
        raise OSError(ctypes.get_last_error(), "GetProcessTimes failed")
    return (created.high << 32) | created.low


def verify_live_codex(handle):
    """Refuse unless the pinned process is still running and is codex.exe."""
    code = wintypes.DWORD()
    if not kernel.GetExitCodeProcess(handle, ctypes.byref(code)):
        raise OSError(ctypes.get_last_error(), "GetExitCodeProcess failed")
    if code.value != STILL_ACTIVE:
        raise RuntimeError("target process has exited; refusing to inject")
    size = wintypes.DWORD(32768)
    buffer = ctypes.create_unicode_buffer(size.value)
    if not kernel.QueryFullProcessImageNameW(handle, 0, buffer, ctypes.byref(size)):
        raise OSError(ctypes.get_last_error(), "QueryFullProcessImageNameW failed")
    if not buffer.value.lower().endswith("\\codex.exe"):
        raise RuntimeError("target process is not codex.exe; refusing to inject")


def send(handle, chars):
    records = []
    for char in chars:
        vk, scan = (0x0D, 0x1C) if char == "\r" else ((0x09, 0x0F) if char == "\t" else (0, 0))
        for down in (True, False):
            record = InputRecord()
            record.type = 1  # KEY_EVENT
            record.event.key = KeyEvent(down, 1, vk, scan,
                                        "\x00" if char in ("\r", "\t") else char, 0)
            records.append(record)
    array = (InputRecord * len(records))(*records)
    written = wintypes.DWORD()
    if not kernel.WriteConsoleInputW(handle, array, len(records), ctypes.byref(written)):
        raise OSError(ctypes.get_last_error(), "WriteConsoleInputW failed")
    if written.value != len(records):
        raise RuntimeError(f"incomplete console input: {written.value}/{len(records)}")
    return written.value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--created-filetime", type=int, required=True)
    message_group = parser.add_mutually_exclusive_group(required=True)
    message_group.add_argument("--message")  # back-compat; prefer --message-b64
    message_group.add_argument("--message-b64")
    parser.add_argument("--submit", choices=("enter", "tab", "auto"), default="enter")
    parser.add_argument("--session-file")
    parser.add_argument("--lock-file")
    parser.add_argument("--log", required=True)
    args = parser.parse_args()
    log = Path(args.log)
    log.parent.mkdir(parents=True, exist_ok=True)
    outcome = {"at": datetime.now(timezone.utc).isoformat(), "pid": args.pid}
    process = None
    try:
        if args.message_b64 is not None:
            message = base64.b64decode(args.message_b64, validate=True).decode("utf-8")
        else:
            message = args.message
        process = open_process(args.pid)
        actual = creation_filetime(process)
        if actual != args.created_filetime:
            raise RuntimeError("target PID creation time changed; refusing to inject")
        if args.lock_file and args.pid not in lock_owners(args.lock_file):
            raise RuntimeError("target PID does not own the specified Codex session lock")
        submit = args.submit
        if submit == "auto":
            if not args.session_file or not args.lock_file:
                raise RuntimeError("auto submit requires a session file and lock file")
            state, task_boundary = latest_turn_state(args.session_file)
            submit = "tab" if state == "busy" else "enter"
            outcome["turn_state"] = state
            if state == "busy" and already_queued(log, args.pid, task_boundary):
                outcome.update(ok=True, skipped="already queued for active turn", submit="tab")
                with log.open("a", encoding="utf-8") as stream:
                    stream.write(json.dumps(outcome, ensure_ascii=False) + "\n")
                return 0
        kernel.FreeConsole()  # detach from the hidden job host if attached
        verify_live_codex(process)
        if not kernel.AttachConsole(args.pid):
            raise OSError(ctypes.get_last_error(), "AttachConsole failed")
        handle = None
        try:
            handle = kernel.CreateFileW("CONIN$", 0xC0000000, 3, None, 3, 0, None)
            if handle == wintypes.HANDLE(-1).value:
                raise OSError(ctypes.get_last_error(), "CreateFileW CONIN$ failed")
            text_count = send(handle, message)
            time.sleep(1.0)  # Codex can treat a burst as paste; submit separately
            submit_count = send(handle, "\r" if submit == "enter" else "\t")
            outcome.update(ok=True, text_events=text_count, submit_events=submit_count, submit=submit)
        finally:
            if handle and handle != wintypes.HANDLE(-1).value:
                kernel.CloseHandle(handle)
            kernel.FreeConsole()
    except Exception as error:
        outcome.update(ok=False, error=str(error))
    finally:
        if process:
            kernel.CloseHandle(process)  # held until after FreeConsole: pins the PID
    with log.open("a", encoding="utf-8") as stream:
        stream.write(json.dumps(outcome, ensure_ascii=False) + "\n")
    return 0 if outcome["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
