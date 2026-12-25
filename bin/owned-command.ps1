function Protect-AiCommand([Diagnostics.ProcessStartInfo]$Info) {
    if (-not $IsWindows) { return }
    # The broker passes the argument vector intact. No shell interpolation.
    $Info.ArgumentList.Insert(0, $Info.FileName)
    $Info.ArgumentList.Insert(0, [string][Diagnostics.Process]::GetCurrentProcess().StartTime.ToFileTimeUtc())
    $Info.ArgumentList.Insert(0, (Join-Path $PSScriptRoot 'owned-command.py'))
    $Info.ArgumentList.Insert(0, '-I')
    $Info.FileName = (Get-Command python.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
}
