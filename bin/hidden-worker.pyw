"""GUI-subsystem broker: run a background PowerShell with no console allocation.

The broker is launched with pythonw.exe. It owns and waits for its one child,
preserves stdout/stderr and a receipt, and never launches through a shell.
"""
import base64
import ctypes
from ctypes import wintypes
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys
import traceback
import uuid


class BasicLimit(ctypes.Structure):
    _fields_ = [('process_time', ctypes.c_int64), ('job_time', ctypes.c_int64),
                ('flags', wintypes.DWORD), ('minimum_working_set', ctypes.c_size_t),
                ('maximum_working_set', ctypes.c_size_t), ('active_processes', wintypes.DWORD),
                ('affinity', ctypes.c_size_t), ('priority', wintypes.DWORD), ('scheduling', wintypes.DWORD)]


class IoCounters(ctypes.Structure):
    _fields_ = [(name, ctypes.c_uint64) for name in ('read_ops', 'write_ops', 'other_ops', 'read_bytes', 'write_bytes', 'other_bytes')]


class ExtendedLimit(ctypes.Structure):
    _fields_ = [('basic', BasicLimit), ('io', IoCounters),
                ('process_memory', ctypes.c_size_t), ('job_memory', ctypes.c_size_t),
                ('peak_process_memory', ctypes.c_size_t), ('peak_job_memory', ctypes.c_size_t)]


def child_job():
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
    kernel.CreateJobObjectW.restype = wintypes.HANDLE
    kernel.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    kernel.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel.CreateIoCompletionPort.argtypes = [wintypes.HANDLE, wintypes.HANDLE, ctypes.c_size_t, wintypes.DWORD]
    kernel.CreateIoCompletionPort.restype = wintypes.HANDLE
    kernel.GetQueuedCompletionStatus.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD), ctypes.POINTER(ctypes.c_size_t), ctypes.POINTER(ctypes.c_void_p), wintypes.DWORD]
    job = kernel.CreateJobObjectW(None, None)
    if not job:
        raise ctypes.WinError(ctypes.get_last_error())
    limits = ExtendedLimit()
    limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE; no resource caps.
    if not kernel.SetInformationJobObject(job, 9, ctypes.byref(limits), ctypes.sizeof(limits)):
        error = ctypes.get_last_error()
        kernel.CloseHandle(job)
        raise ctypes.WinError(error)
    port = kernel.CreateIoCompletionPort(wintypes.HANDLE(-1), None, 0, 1)
    class PortInfo(ctypes.Structure):
        _fields_ = [('key', ctypes.c_void_p), ('port', wintypes.HANDLE)]
    info = PortInfo(1, port)
    if not port or not kernel.SetInformationJobObject(job, 7, ctypes.byref(info), ctypes.sizeof(info)):
        error = ctypes.get_last_error()
        if port: kernel.CloseHandle(port)
        kernel.CloseHandle(job)
        raise ctypes.WinError(error)
    return kernel, job, port


def main():
    executable, encoded, working_directory = sys.argv[1:4]
    log_root = Path(os.environ['LOCALAPPDATA']) / 'AIAgents' / 'workers'
    log_root.mkdir(parents=True, exist_ok=True)
    run = log_root / uuid.uuid4().hex
    run.mkdir()
    receipt = {'broker_pid': os.getpid(), 'started': datetime.datetime.now(datetime.timezone.utc).isoformat(),
               'executable': executable, 'working_directory': working_directory}
    def save():
        (run / 'receipt.json').write_text(json.dumps(receipt, indent=2), encoding='utf-8')
    save()
    try:
        # Validate before launching, retaining the original UTF-16 command for pwsh.
        base64.b64decode(encoded, validate=True).decode('utf-16-le')
        env = os.environ.copy()
        env['AIAGENTS_SILENT'] = '1'
        # A worker must not impersonate the interactive fork tab it came from.
        # WT_SESSION/AI_TAB inheritance previously let profile code target that
        # tab and turn a background refresh into another visible pane.
        for name in ('WT_SESSION', 'WT_PROFILE_ID', 'AI_TAB', 'AIAGENTS_TAB', 'AIAGENTS_OWNER_PID',
                     'AIAGENTS_HOSTED', 'AIAGENTS_HOST_PID', 'AIAGENTS_INSTANCE', 'AIAGENTS_NO_PANEL'):
            env.pop(name, None)
        kernel, job, port = child_job()
        try:
          with (run / 'stdout.log').open('wb') as out, (run / 'stderr.log').open('wb') as err:
            with subprocess.Popen([executable, '-NoProfile', '-NonInteractive', '-EncodedCommand', encoded],
                                  cwd=working_directory, env=env, stdin=subprocess.DEVNULL,
                                  stdout=out, stderr=err, shell=False,
                                  creationflags=subprocess.CREATE_NO_WINDOW | 0x4) as child:
                # Assign while suspended: no descendant can escape before ownership
                # is established. Closing the broker reaps its owned job tree.
                if not kernel.AssignProcessToJobObject(job, int(child._handle)):
                    error = ctypes.get_last_error()
                    child.kill()
                    raise ctypes.WinError(error)
                nt = ctypes.WinDLL('ntdll')
                nt.NtResumeProcess.argtypes = [wintypes.HANDLE]
                status = nt.NtResumeProcess(int(child._handle))
                if status != 0:
                    child.kill()
                    raise RuntimeError('NtResumeProcess failed: ' + str(status))
                receipt['child_pid'] = child.pid
                save()
                receipt['exit_code'] = child.wait()
                # Some job wrappers return before their own worker finishes.
                # Keep owning the whole tree until Windows reports it empty.
                # An event-driven wait costs no polling or extra shell processes.
                message, key, overlapped = wintypes.DWORD(), ctypes.c_size_t(), ctypes.c_void_p()
                while True:
                    if not kernel.GetQueuedCompletionStatus(port, ctypes.byref(message), ctypes.byref(key), ctypes.byref(overlapped), 0xFFFFFFFF):
                        raise ctypes.WinError(ctypes.get_last_error())
                    if message.value == 4:  # JOB_OBJECT_MSG_ACTIVE_PROCESS_ZERO
                        break
        finally:
            kernel.CloseHandle(job)
            kernel.CloseHandle(port)
    except Exception:
        receipt['exit_code'] = 1
        receipt['error'] = traceback.format_exc()
    finally:
        receipt['finished'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
        save()
    return receipt['exit_code']


if __name__ == '__main__':
    sys.exit(main())
