import ctypes
from ctypes import wintypes
import subprocess
import json
import os
import shutil
import sys
import time

# Paths come from this checkout and the running interpreter, never from a fixed machine layout.
_cs = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'src', 'process-lifetime.cs')
_q = lambda s: s.replace("'", "''")
_pwsh = os.environ.get('AIAGENTS_PWSH') or shutil.which('pwsh.exe') or r'C:\Program Files\PowerShell\7\pwsh.exe'
code = r'''
$ErrorActionPreference='Stop'
Add-Type -Path '__CS__'
[AIAgents.ShellLifetime]::Attach()
[AIAgents.ShellLifetime]::Attach()
$psi=[Diagnostics.ProcessStartInfo]::new()
$psi.FileName='__PY__'
$psi.Arguments='-c "import time; time.sleep(120)"'
$psi.UseShellExecute=$false
$psi.CreateNoWindow=$true
$psi.RedirectStandardOutput=$true
$psi.RedirectStandardError=$true
$child=[Diagnostics.Process]::Start($psi)
@{parent=$PID;child=$child.Id;attached=[AIAgents.ShellLifetime]::IsAttached} | ConvertTo-Json -Compress
[void][Console]::In.ReadLine()
'''.replace('__CS__', _q(_cs)).replace('__PY__', _q(sys.executable))
k=ctypes.WinDLL('kernel32',use_last_error=True)
k.OpenProcess.argtypes=[wintypes.DWORD,wintypes.BOOL,wintypes.DWORD]
k.OpenProcess.restype=wintypes.HANDLE
k.WaitForSingleObject.argtypes=[wintypes.HANDLE,wintypes.DWORD]
k.CloseHandle.argtypes=[wintypes.HANDLE]
with subprocess.Popen([_pwsh,'-NoProfile','-NonInteractive','-Command',code],
    stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,
    creationflags=subprocess.CREATE_NO_WINDOW) as parent:
    handle=None
    try:
        line=parent.stdout.readline()
        if not line: raise RuntimeError(parent.stderr.read())
        row=json.loads(line)
        handle=k.OpenProcess(0x100000,False,row['child'])
        assert handle, ctypes.get_last_error()
        assert k.WaitForSingleObject(handle,0)==258, 'child must be live before shell exit'
        stdout,stderr=parent.communicate('\n',timeout=30)
        assert parent.returncode==0,(stdout,stderr)
        assert k.WaitForSingleObject(handle,10000)==0,'child survived owning shell exit'
        print(json.dumps({'test':'kernel-owned shell lifetime','passed':True,**row}))
    finally:
        if parent.poll() is None:
            parent.kill()
            parent.wait()
        if handle:k.CloseHandle(handle)
