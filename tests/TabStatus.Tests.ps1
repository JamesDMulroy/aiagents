BeforeAll {
    . "$PSScriptRoot\..\src\tab-status.ps1"
}

Describe 'Tab status for OpenCode' {
    It 'sets working status from a busy OpenCode line' {
        $state = New-AiTabStatusState
        $line = '{"id":"ses_1","title":"Fix the footer","directory":"C:/Work/Demo","model":"hy4","busy":true,"tokens":120}'

        $changed = Update-AiTabStatusFromOpenCodeLine -State $state -Line $line

        $changed | Should -BeTrue
        $state.State | Should -Be 'working'
        $state.Model | Should -Be 'hy4'
        $state.Session | Should -Be 'ses_1'
        $state.Name | Should -Be 'Fix the footer'
        $state.Cwd | Should -Be 'C:\Work\Demo'
    }

    It 'returns false when the same OpenCode line does not change state' {
        $state = New-AiTabStatusState
        $line = '{"id":"ses_1","title":"Fix the footer","directory":"C:/Work/Demo","model":"hy4","busy":true,"tokens":120}'

        Update-AiTabStatusFromOpenCodeLine -State $state -Line $line | Should -BeTrue
        Update-AiTabStatusFromOpenCodeLine -State $state -Line $line | Should -BeFalse
    }

    It 'sets idle status when OpenCode is not busy' {
        $state = New-AiTabStatusState
        $line = '{"id":"ses_1","title":"Fix the footer","directory":"C:/Work/Demo","model":"hy4","busy":false,"tokens":120}'

        $changed = Update-AiTabStatusFromOpenCodeLine -State $state -Line $line

        $changed | Should -BeTrue
        $state.State | Should -Be 'idle'
    }

    It 'ignores an empty OpenCode object' {
        $state = New-AiTabStatusState

        $changed = Update-AiTabStatusFromOpenCodeLine -State $state -Line '{}'

        $changed | Should -BeFalse
        $state.State | Should -Be 'idle'
    }

    It 'leaves Name empty when the OpenCode title is null' {
        $state = New-AiTabStatusState
        $line = '{"id":"ses_1","title":null,"directory":"C:/Work/Demo","model":"hy4","busy":true,"tokens":120}'

        Update-AiTabStatusFromOpenCodeLine -State $state -Line $line

        $state.Name | Should -Be ''
    }
}

Describe 'OpenCode session reader' -Skip:(-not (Get-Command python.exe -ErrorAction SilentlyContinue)) {
    It 'reads the current OpenCode session from sqlite' {
        $dbDir = Join-Path $TestDrive 'reads'
        New-Item -ItemType Directory -Path $dbDir -Force | Out-Null
        $dbPath = Join-Path $dbDir 'opencode.db'
        $pythonCode = @'
import sqlite3
import sys
import time

db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE session_v2 (id, directory, title, model, agent, time_busy, time_idle, idle_outcome, tokens_input, tokens_output, tokens_cache_read, time_created, time_updated)")
now = int(time.time() * 1000)
db.execute("INSERT INTO session_v2 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", (
    "ses_demo", "C:/Work/Demo", "Demo", '{"id":"hy4","providerID":"opencode-go"}',
    "build", 1000, 0, None, 10, 20, 30, now, now))
db.commit()
db.close()
'@
        & python.exe -I -c $pythonCode $dbPath

        $result = Read-AiTabStatusOpenCodeSession -DbPath $dbPath -Cwd 'C:\Work\Demo' -Since ([DateTime]::UtcNow.AddMinutes(-5))
        $session = $result | ConvertFrom-Json

        $session.model | Should -Be 'hy4'
        $session.busy | Should -BeTrue
    }

    It 'returns no session for a different directory' {
        $dbDir = Join-Path $TestDrive 'other'
        New-Item -ItemType Directory -Path $dbDir -Force | Out-Null
        $dbPath = Join-Path $dbDir 'opencode.db'
        $pythonCode = @'
import sqlite3
import sys
import time

db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE session_v2 (id, directory, title, model, agent, time_busy, time_idle, idle_outcome, tokens_input, tokens_output, tokens_cache_read, time_created, time_updated)")
now = int(time.time() * 1000)
db.execute("INSERT INTO session_v2 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", (
    "ses_demo", "C:/Work/Demo", "Demo", '{"id":"hy4","providerID":"opencode-go"}',
    "build", 1000, 0, None, 10, 20, 30, now, now))
db.commit()
db.close()
'@
        & python.exe -I -c $pythonCode $dbPath

        $result = Read-AiTabStatusOpenCodeSession -DbPath $dbPath -Cwd 'C:\Work\Other' -Since ([DateTime]::UtcNow.AddMinutes(-5))

        ($null -eq $result -or $result -eq '{}') | Should -BeTrue
    }

    It 'follows a live OpenCode database end to end' {
        $dbDir = Join-Path $TestDrive 'live'
        New-Item -ItemType Directory -Path $dbDir -Force | Out-Null
        $dbPath = Join-Path $dbDir 'opencode.db'
        $state = Join-Path $TestDrive 'state'
        New-Item -ItemType Directory -Path $state -Force | Out-Null
        $pythonCode = @'
import sqlite3
import sys
import time

db = sqlite3.connect(sys.argv[1])
db.execute("CREATE TABLE session_v2 (id, directory, title, model, agent, time_busy, time_idle, idle_outcome, tokens_input, tokens_output, tokens_cache_read, time_created, time_updated)")
now = int(time.time() * 1000)
db.execute("INSERT INTO session_v2 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", (
    "ses_demo", "C:/Work/Demo", "Demo", '{"id":"hy4","providerID":"opencode-go"}',
    "build", 0, 1000, None, 10, 20, 30, now, now))
db.commit()
db.close()
'@
        & python.exe -I -c $pythonCode $dbPath

        $sync = [pscustomobject]@{ State = 'idle'; Stop = $false }
        $runspace = [powershell]::Create()
        $null = $runspace.AddScript({
            param($watchSync, $watchConfigDir, $watchStateDir, $watchSource)
            # a new runspace starts empty: load the functions under test into it
            . $watchSource
            Invoke-AiTabStatusWatcher -Sync $watchSync -Brand opencode -ConfigDir $watchConfigDir -Cwd 'C:\Work\Demo' -OwnerPid 0 -StateDir $watchStateDir -Since ([DateTime]::UtcNow.AddSeconds(-5)) -AgentPid 4242
        }).AddArgument($sync).AddArgument($dbDir).AddArgument($state).AddArgument((Join-Path $PSScriptRoot '..\src\tab-status.ps1'))
        $async = $runspace.BeginInvoke()
        try {
            $updateCode = 'import sqlite3, sys; db=sqlite3.connect(sys.argv[1]); db.execute("UPDATE session_v2 SET time_busy = 2000, time_idle = 1000"); db.commit(); db.close()'
            & python.exe -I -c $updateCode $dbPath
            $deadline = [DateTime]::UtcNow.AddSeconds(15)
            while ($sync.State -ne 'working' -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
            $sync.State | Should -Be 'working'
            (Test-Path (Join-Path $state 'models\opencode-4242.json')) | Should -BeTrue

            $updateCode = 'import sqlite3, sys; db=sqlite3.connect(sys.argv[1]); db.execute("UPDATE session_v2 SET time_busy = 1000, time_idle = 2000"); db.commit(); db.close()'
            & python.exe -I -c $updateCode $dbPath
            $deadline = [DateTime]::UtcNow.AddSeconds(15)
            while ($sync.State -ne 'idle' -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
            $sync.State | Should -Be 'idle'
        }
        finally {
            $sync.Stop = $true
            $runspace.EndInvoke($async)
            $runspace.Dispose()
        }
        (Test-Path (Join-Path $state 'models\opencode-4242.json')) | Should -BeFalse
    }
}

Describe 'OpenCode launcher' {
    It 'oc launcher wires tab status' {
        $launcher = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot '..\bin\opencode-launch.ps1')
        $launcher | Should -Match 'Start-AiTabStatus -Brand opencode'
        $launcher | Should -Match 'Stop-AiTabStatus'
        $launcher | Should -Match 'AIAGENTS_TAB_STATUS'
    }
}
