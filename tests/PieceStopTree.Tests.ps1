Describe 'Worker and slot job lifetime' -Skip:(-not $IsWindows) {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../bin/owned-command.ps1')
    }
    It 'cleans up a descendant on <mode> without waiting for inherited pipes' -ForEach @(
        @{ mode='return' }, @{ mode='cancel' }, @{ mode='caller loss' }
    ) {
        $marker = Join-Path $TestDrive "$mode.pid"
        $psi = [Diagnostics.ProcessStartInfo]::new((Get-Command python.exe).Source)
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $source = @'
import subprocess,sys,time,pathlib
p = subprocess.Popen([sys.executable, '-c', 'import time;time.sleep(60)'],
                     creationflags=subprocess.CREATE_NO_WINDOW)
tmp = pathlib.Path(sys.argv[1]+'.tmp')
tmp.write_text(str(p.pid))
tmp.replace(sys.argv[1])
print("ready", flush=True)
if sys.argv[2] == "return":
    end = time.monotonic()+25
    while not pathlib.Path(sys.argv[1]+'.release').exists() and time.monotonic()<end:
        time.sleep(.05)
else:
    time.sleep(60)
sys.exit(17)
'@
        foreach ($a in @('-c',$source,$marker,$mode)) { $psi.ArgumentList.Add($a) }
        Protect-AiCommand $psi
        if ($mode -eq 'caller loss') {
            # A dedicated caller owns the broker and exits after the child is visible.
            $inner = @($psi.FileName) + @($psi.ArgumentList)
            $psi.ArgumentList.Clear()
            $caller = @'
import subprocess,sys,time,pathlib,ctypes
k=ctypes.WinDLL("kernel32")
t=(ctypes.c_uint64*4)()
assert k.GetProcessTimes(ctypes.c_void_p(-1),*(ctypes.byref(t,8*i) for i in range(4)))
args=sys.argv[1:]
args[3]=str(t[0])
subprocess.Popen(args,creationflags=subprocess.CREATE_NO_WINDOW)
end = time.monotonic()+25
while not pathlib.Path(args[-2]+'.release').exists() and time.monotonic()<end:
    time.sleep(.05)
'@
            foreach ($a in (@('-c',$caller) + $inner)) { $psi.ArgumentList.Add($a) }
        }
        $owner = [Diagnostics.Process]::Start($psi)
        try {
            $owner.StandardInput.Close()
            $err = $owner.StandardError.ReadToEndAsync()
            $out = $owner.StandardOutput.ReadToEndAsync()
            for ($i=0; $i -lt 400 -and !(Test-Path $marker -PathType Leaf); $i++) { Start-Sleep -Milliseconds 50 }
            if (!(Test-Path $marker)) { throw "no marker: $( if ($err.IsCompleted) { $err.Result } )" }
            $leaf = Get-Process -Id ([int](Get-Content -Raw $marker))
            $null = $leaf.Handle  # track the exact process even after its PID is reused
            Set-Content -LiteralPath "$marker.release" -Value 'release'
            if ($mode -eq 'cancel') { $owner.Kill() }
            $owner.WaitForExit(8000) | Should -BeTrue
            if ($mode -eq 'return') {
                $leaf.HasExited | Should -BeTrue -Because 'a successful broker return requires a drained job'
            }
            $leaf.WaitForExit(5000) | Should -BeTrue
            $out.Wait(3000) | Should -BeTrue
            if ($mode -eq 'return') {
                $owner.ExitCode | Should -Be 17
                $out.Result.Trim() | Should -Be 'ready'
            }
        } finally {
            if (!$owner.HasExited) { $owner.Kill() }
            $owner.Dispose()
        }
    }
}