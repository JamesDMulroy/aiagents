"""Run a hidden command with a caller guard and an independently drainable child job."""
import ctypes
from ctypes import wintypes
import os
from pathlib import Path
import runpy
import subprocess
import sys
import time


def drain(kernel, job):
    """Wait for all job members, including descendants with no inherited pipes."""
    kernel.QueryInformationJobObject.argtypes = [
        wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p]
    kernel.TerminateJobObject.argtypes = [wintypes.HANDLE, wintypes.UINT]
    # JOBOBJECT_BASIC_ACCOUNTING_INFORMATION: four LARGE_INTEGERs, then
    # TotalPageFaultCount, TotalProcesses, ActiveProcesses, TotalTerminatedProcesses.
    accounting = (wintypes.DWORD * 12)()
    deadline = time.monotonic() + 10
    stopping = False
    while True:
        if not kernel.QueryInformationJobObject(
                job, 1, ctypes.byref(accounting), ctypes.sizeof(accounting), None):
            raise ctypes.WinError(ctypes.get_last_error())
        if not accounting[10]:
            return
        if not stopping:
            if not kernel.TerminateJobObject(job, 125):
                raise ctypes.WinError(ctypes.get_last_error())
            stopping = True
        elif time.monotonic() >= deadline:
            raise TimeoutError("owned process tree did not drain")
        time.sleep(.02)


def run(child_job, kernel, owner):
    _, job, port = child_job()
    child = None
    try:
        # The outer guard already covers the child if this broker dies in
        # the interval between creation and assignment to the inner job.
        child = subprocess.Popen(sys.argv[2:], stdin=subprocess.DEVNULL,
                                 stdout=sys.stdout, stderr=sys.stderr,
                                 creationflags=subprocess.CREATE_NO_WINDOW | 0x4)
        if not kernel.AssignProcessToJobObject(job, int(child._handle)):
            error = ctypes.get_last_error()
            child.kill()
            raise ctypes.WinError(error)
        if kernel.WaitForSingleObject(owner, 0) != 258:
            return 125
        nt = ctypes.WinDLL("ntdll")
        nt.NtResumeProcess.argtypes = [wintypes.HANDLE]
        if nt.NtResumeProcess(int(child._handle)):
            raise RuntimeError("could not resume owned command")
        handles = (wintypes.HANDLE * 2)(owner, int(child._handle))
        kernel.WaitForMultipleObjects.argtypes = [
            wintypes.DWORD, ctypes.POINTER(wintypes.HANDLE), wintypes.BOOL, wintypes.DWORD]
        kernel.WaitForMultipleObjects.restype = wintypes.DWORD
        # Kernel wait wakes on owner loss or command completion without polling.
        result = kernel.WaitForMultipleObjects(2, handles, False, 0xFFFFFFFF)
        if result == 0:
            return 125
        if result != 1:
            raise ctypes.WinError(ctypes.get_last_error())
        return child.wait()
    finally:
        try:
            drain(kernel, job)
        finally:
            kernel.CloseHandle(job)
            kernel.CloseHandle(port)
            if child is not None:
                child.wait(timeout=10)


def main():
    child_job = runpy.run_path(str(Path(__file__).with_name("hidden-worker.pyw")))["child_job"]
    # The guard is held until broker exit, including forced termination.
    kernel, guard, guard_port = child_job()
    kernel.GetCurrentProcess.restype = wintypes.HANDLE
    if not kernel.AssignProcessToJobObject(guard, kernel.GetCurrentProcess()):
        raise ctypes.WinError(ctypes.get_last_error())
    kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel.OpenProcess.restype = wintypes.HANDLE
    owner = kernel.OpenProcess(0x101000, False, os.getppid())
    if not owner:
        return 125
    try:
        times = (ctypes.c_uint64 * 4)()
        kernel.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.c_void_p] * 4
        if not kernel.GetProcessTimes(owner, *(ctypes.byref(times, 8*i) for i in range(4))):
            return 125
        if times[0] != int(sys.argv[1]):
            return 125
        kernel.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
        if kernel.WaitForSingleObject(owner, 0) != 258:
            return 125
        return run(child_job, kernel, owner)
    finally:
        kernel.CloseHandle(owner)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print("owned command failed:", exc, file=sys.stderr)
        sys.exit(125)
