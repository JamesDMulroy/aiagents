#requires -Version 7.0
# Scheduler tests: cron semantics, timer parsing, job command quoting.
# Pure logic only - nothing here spawns a process, starts the daemon or writes a job.

BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Scratch = Join-Path (Join-Path $script:Repo '.tmp') ("aiagents-sched-tests-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Scratch | Out-Null
    $env:LOCALAPPDATA = $script:Scratch
    $env:AIAGENTS_SILENT = '1'
    . (Join-Path $script:Repo 'src\agents.ps1')
    . (Join-Path $script:Repo 'src\schedule.ps1')
    . (Join-Path $script:Repo 'src\scheduler.ps1')
    # 2026-06-01 is a Monday; 2026-06-07 a Sunday
    $script:mon1 = [datetime]'2026-06-01 00:00'
    $script:tue2 = [datetime]'2026-06-02 00:00'
    $script:sun7 = [datetime]'2026-06-07 00:00'
    $script:mon8 = [datetime]'2026-06-08 00:00'
}
AfterAll { Remove-Item -LiteralPath $script:Scratch -Recurse -Force -ErrorAction SilentlyContinue }

Describe 'Test-AiCronMatch (Vixie semantics)' {
    It 'weekday 09:00 matches a Monday and not a Sunday' {
        Test-AiCronMatch '0 9 * * 1-5' -When ([datetime]'2026-06-01 09:00') | Should -BeTrue
        Test-AiCronMatch '0 9 * * 1-5' -When ([datetime]'2026-06-07 09:00') | Should -BeFalse
    }
    It 'dom and dow both restricted -> OR' {
        Test-AiCronMatch '0 0 2 * MON' -When $script:tue2 | Should -BeTrue    # dom hit, dow miss
        Test-AiCronMatch '0 0 2 * MON' -When $script:mon8 | Should -BeTrue    # dom miss, dow hit
        Test-AiCronMatch '0 0 2 * MON' -When $script:sun7 | Should -BeFalse   # both miss
    }
    It 'a field starting with * is unrestricted -> AND' {
        Test-AiCronMatch '0 0 */2 * 1' -When $script:mon1 | Should -BeTrue    # 1 in 1,3,5.. and Monday
        Test-AiCronMatch '0 0 */2 * 1' -When $script:sun7 | Should -BeFalse   # 7 in the list but not Monday
        Test-AiCronMatch '0 0 */2 * 1' -When $script:mon8 | Should -BeFalse   # Monday but 8 not in the list
    }
    It 'a single value with a step means value..max' {
        Test-AiCronMatch '5/15 * * * *' -When ([datetime]'2026-06-01 10:05') | Should -BeTrue
        Test-AiCronMatch '5/15 * * * *' -When ([datetime]'2026-06-01 10:20') | Should -BeTrue
        Test-AiCronMatch '5/15 * * * *' -When ([datetime]'2026-06-01 10:10') | Should -BeFalse
    }
    It 'accepts names and dow 7 as Sunday' {
        Test-AiCronMatch '0 0 * jun sun' -When $script:sun7 | Should -BeTrue
        Test-AiCronMatch '0 0 * * 7' -When $script:sun7 | Should -BeTrue
    }
    It 'rejects a malformed expression' {
        { Test-AiCronMatch '0 0 * *' } | Should -Throw
    }
}

Describe '_ai-parse-interval and _ai-parse-at' {
    It 'parses s/m/h/d and bare seconds (returns seconds)' {
        _ai-parse-interval '30s' | Should -Be 30
        _ai-parse-interval '5m'  | Should -Be 300
        _ai-parse-interval '2h'  | Should -Be 7200
        _ai-parse-interval '1d'  | Should -Be 86400
        _ai-parse-interval '90'  | Should -Be 90
    }
    It 'rejects garbage' { { _ai-parse-interval '5x' } | Should -Throw }
    It 'HH:mm already past today rolls to tomorrow' {
        $now = [datetime]'2026-06-01 18:00'
        (_ai-parse-at '17:30' -Now $now) | Should -Be ([datetime]'2026-06-02 17:30')
        (_ai-parse-at '18:30' -Now $now) | Should -Be ([datetime]'2026-06-01 18:30')
    }
    It 'understands "tomorrow HH:mm"' {
        (_ai-parse-at 'tomorrow 09:00' -Now ([datetime]'2026-06-01 18:00')) | Should -Be ([datetime]'2026-06-02 09:00')
    }
}

Describe '_ai-build-jobcmd quoting' {
    It 'builds an OpenCode run command and model option (opencode)' {
        $job = _ai-build-jobcmd -OpenCode 'say hi'
        $job.Kind | Should -Be 'opencode'
        $job.Line | Should -Match 'opencode run'
        $job.Line | Should -Match 'say hi'

        $modelJob = _ai-build-jobcmd -OpenCode 'say hi' -OpenCodeModel 'opencode-go/hy4'
        $modelJob.Line | Should -Match "-m '?opencode-go/hy4'?"
    }
    It 'embeds a Claude prompt so $ and quotes arrive literally' {
        $line = (_ai-build-jobcmd -Claude 'say "hi" to $env:USERNAME; total=$(Get-Date)').Line
        $line | Should -Match "-p 'say `"hi`" to \`$env:USERNAME; total=\`$\(Get-Date\)'"
    }
    It "doubles single quotes" {
        $line = (_ai-build-jobcmd -Codex "it's done").Line
        $line | Should -Match "it''s done"
    }
    It 'resumes an exact Codex session with a follow-up prompt' {
        $id = '01a100bc-4314-7823-8a43-e57ef1ce08d0'
        $line = (_ai-build-jobcmd -Codex "continue Alex's repair" -Resume $id -CodexHome 'C:\Users\alice\.codex-alt').Line
        $line | Should -Match "\`$env:CODEX_HOME='C:\\Users\\alice\\.codex-alt';"
        $line | Should -Match ('codex exec resume --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox')
        $line | Should -Match $id
        $line | Should -Match "continue Alex''s repair"
    }
    It 'refuses an ambiguous Codex resume target' {
        { _ai-build-jobcmd -Codex 'continue' -Resume 'last' } | Should -Throw
    }
    It 'binds a live console reminder to PID and creation time with a separate submit key' {
        $pythonw = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\pythonw.exe'
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $pythonw) | Out-Null
        New-Item -ItemType File -Force -Path $pythonw | Out-Null
        Mock Get-Process { [pscustomobject]@{ ProcessName = 'codex'; StartTime = [datetime]'2026-10-05T01:00:00Z' } }
        $line = (_ai-build-jobcmd -Codex "Alex's reminder" -TargetPid 4236 -Submit tab).Line
        $line | Should -Match '--pid 4236 --created-filetime \d+'
        $line | Should -Match '--submit tab'
        $line | Should -Match "Alex''s reminder"
        $line | Should -Match 'console-inject.py'
    }
    It 'refuses a resume target mixed with live PID delivery' {
        { _ai-build-jobcmd -Codex 'continue' -TargetPid 4236 -Resume '01a100bc-4314-7823-8a43-e57ef1ce08d0' } | Should -Throw
    }
    It 'builds an automatic submit job tied to one session and its writer lock' {
        $id = '01a100cf-4310-7011-a4ab-4298e31ffa60'
        $homePath = Join-Path $script:Scratch 'codex-home'
        $sessionDir = Join-Path $homePath 'sessions\2026\10\05'
        $lockDir = Join-Path $homePath 'thread-writer-locks'
        New-Item -ItemType Directory -Force -Path $sessionDir,$lockDir | Out-Null
        New-Item -ItemType File -Force -Path (Join-Path $sessionDir "rollout-$id.jsonl"),(Join-Path $lockDir "$id.lock") | Out-Null
        Mock Get-Process { [pscustomobject]@{ ProcessName = 'codex'; StartTime = [datetime]'2026-10-05T01:00:00Z' } }
        $line = (_ai-build-jobcmd -Codex 'continue' -TargetPid 4236 -Submit auto -SessionId $id -CodexHome $homePath).Line
        $line | Should -Match '--submit auto'
        $line | Should -Match '--session-file'
        $line | Should -Match '--lock-file'
        $line | Should -Match $id
    }
}

Describe '_ai-job-is-ai' {
    It 'recognizes OpenCode jobs by kind or command (opencode)' {
        _ai-job-is-ai ([pscustomobject]@{ CmdKind = 'opencode'; Command = '' }) | Should -BeTrue
        _ai-job-is-ai ([pscustomobject]@{ CmdKind = ''; Command = 'opencode run hi' }) | Should -BeTrue
    }
}

Describe 'New-AiTimer guards' {
    It 'refuses -Full with -Repeat unless -MaxRuns is given' {
        { New-AiTimer -In 1m -Repeat -Full -Command 'x' -WarningAction SilentlyContinue } | Should -Throw
    }

    It 'New-AiTimer.*OpenCode creates timer and cron jobs' {
        function Start-AiScheduler { }
        Mock Start-AiScheduler { }
        $timerId = New-AiTimer 1h -OpenCode 'say hi'
        $cronId = New-AiCron '0 9 * * *' -OpenCode 'say hi' -OpenCodeModel 'opencode-go/hy4'

        $timer = Get-AiJob | Where-Object Id -eq $timerId
        $cron = Get-AiJob | Where-Object Id -eq $cronId
        $timer.CmdKind | Should -Be 'opencode'
        $timer.Command | Should -Match 'opencode run'
        $cron.CmdKind | Should -Be 'opencode'
        $cron.Command | Should -Match 'opencode run'
        $cron.Command | Should -Match 'opencode-go/hy4'
    }
}

Describe '_ai-sched-config ranges' {
    It 'keeps the keepalive default for a negative value' {
        $configDir = Join-Path $env:LOCALAPPDATA 'AIAgents'
        New-Item -ItemType Directory -Force -Path $configDir | Out-Null
        Set-Content -LiteralPath (Join-Path $configDir 'config.json') -Value '{"keepaliveSec":-1}'
        (_ai-sched-config).KeepaliveSec | Should -Be 600
    }
    It 'keeps the minFreeMB default for a non-numeric value' {
        $configDir = Join-Path $env:LOCALAPPDATA 'AIAgents'
        New-Item -ItemType Directory -Force -Path $configDir | Out-Null
        Set-Content -LiteralPath (Join-Path $configDir 'config.json') -Value '{"minFreeMB":"nope"}'
        (_ai-sched-config).MinFreeMB | Should -Be 0
    }
}
