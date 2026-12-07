function New-AiTabStatusState {
    @{ State = 'idle'; Model = ''; Session = ''; Name = ''; Cwd = '' }
}

function _ai-tab-status-title {
    param([string] $Value)

    return ($Value -replace '\s+', ' ').Trim()
}

function Update-AiTabStatusFromOpenCodeLine {
    param(
        [hashtable] $State,
        [string] $Line
    )

    try {
        $record = $Line | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return $false
    }

    $changed = $false

    if ($null -ne $record.busy) {
        $newState = if ([bool] $record.busy) { 'working' } else { 'idle' }
        if ($State.State -ne $newState) {
            $State.State = $newState
            $changed = $true
        }
    }

    if ($null -ne $record.model -and $State.Model -ne $record.model) {
        $State.Model = $record.model
        $changed = $true
    }

    if ($null -ne $record.id -and $State.Session -ne $record.id) {
        $State.Session = $record.id
        $changed = $true
    }

    if ($null -ne $record.title -and [string]::IsNullOrEmpty([string] $State.Name)) {
        $newName = _ai-tab-status-title ([string] $record.title)
        if ($State.Name -ne $newName) {
            $State.Name = $newName
            $changed = $true
        }
    }

    if ($null -ne $record.directory) {
        $newCwd = ([string] $record.directory).Replace('/', '\')
        if ($State.Cwd -ne $newCwd) {
            $State.Cwd = $newCwd
            $changed = $true
        }
    }

    return $changed
}

function Read-AiTabStatusOpenCodeSession {
    param(
        [string] $DbPath,
        [string] $Cwd,
        [object] $Since
    )

    $process = $null
    try {
        # more than one python.exe on PATH returns an array whose .Source is not one path
        $python = Get-Command python.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1
        $sinceMs = ([DateTimeOffset] $Since).ToUnixTimeMilliseconds()
        $startInfo = [Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $python.Source
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        [void] $startInfo.ArgumentList.Add('-I')
        [void] $startInfo.ArgumentList.Add((Join-Path $PSScriptRoot '..\bin\opencode-session-line.py'))
        [void] $startInfo.ArgumentList.Add('--db')
        [void] $startInfo.ArgumentList.Add($DbPath)
        [void] $startInfo.ArgumentList.Add('--cwd')
        [void] $startInfo.ArgumentList.Add($Cwd)
        [void] $startInfo.ArgumentList.Add('--since-ms')
        [void] $startInfo.ArgumentList.Add([string] $sinceMs)

        $process = [Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        if (-not $process.Start()) {
            return $null
        }
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(5000)) {
            $process.Kill()
            [void] $process.WaitForExit()
            return $null
        }
        return $outputTask.GetAwaiter().GetResult().Trim()
    }
    catch {
        if ($null -ne $process) {
            try {
                if (-not $process.HasExited) {
                    $process.Kill()
                }
            }
            catch {
            }
        }
        return $null
    }
    finally {
        if ($null -ne $process) {
            $process.Dispose()
        }
    }
}

function Get-AiTabStatusOpenCodeSource {
    param(
        [string] $ConfigDir,
        [string] $Cwd,
        [object] $Since
    )

    $lastLine = $null
    [pscustomobject]@{
        Poll = {
            param([int] $Tick)

            if (($Tick % 4) -ne 0) {
                return $null
            }

            $line = Read-AiTabStatusOpenCodeSession `
                -DbPath (Join-Path $ConfigDir 'opencode.db') `
                -Cwd $Cwd `
                -Since $Since
            if ([string]::IsNullOrEmpty($line) -or $line -eq $lastLine) {
                return $null
            }

            $lastLine = $line
            return $line
        }.GetNewClosure()
    }
}

# Follows one agent's session until $Sync.Stop is set or the owner process ends.
# Each change goes to $Sync.State and to the sidecar <StateDir>\models\<brand>-<AgentPid>.json
# (model + session_name, as the Claude status line writes); the sidecar is removed on exit.
function Invoke-AiTabStatusWatcher {
    param(
        [Parameter(Mandatory)] [object] $Sync,
        [Parameter(Mandatory)] [ValidateSet('opencode')] [string] $Brand,
        [Parameter(Mandatory)] [string] $ConfigDir,
        [Parameter(Mandatory)] [string] $Cwd,
        [int] $OwnerPid = 0,
        [Parameter(Mandatory)] [string] $StateDir,
        [object] $Since = [DateTime]::UtcNow,
        [Parameter(Mandatory)] [int] $AgentPid,
        [int] $IntervalMs = 1000
    )

    $dbPath = Join-Path $ConfigDir 'opencode.db'
    $modelsDir = Join-Path $StateDir 'models'
    $sidecar = Join-Path $modelsDir "$Brand-$AgentPid.json"
    $state = New-AiTabStatusState
    try {
        while (-not $Sync.Stop) {
            if ($OwnerPid -gt 0 -and -not (Get-Process -Id $OwnerPid -ErrorAction SilentlyContinue)) {
                break
            }
            $line = Read-AiTabStatusOpenCodeSession -DbPath $dbPath -Cwd $Cwd -Since $Since
            if (-not [string]::IsNullOrEmpty($line) -and $line -ne '{}' -and
                (Update-AiTabStatusFromOpenCodeLine -State $state -Line $line)) {
                [void] [IO.Directory]::CreateDirectory($modelsDir)
                $record = [ordered]@{
                    brand = $Brand
                    model = $state.Model
                    session = $state.Session
                    session_name = $state.Name
                    cwd = $state.Cwd
                    state = $state.State
                }
                [IO.File]::WriteAllText($sidecar, ($record | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($false))
                $Sync.State = $state.State
            }
            $waited = 0
            while (-not $Sync.Stop -and $waited -lt $IntervalMs) {
                Start-Sleep -Milliseconds 100
                $waited += 100
            }
        }
    }
    finally {
        Remove-Item -LiteralPath $sidecar -Force -ErrorAction SilentlyContinue
    }
}
