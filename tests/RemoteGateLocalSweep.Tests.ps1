#requires -Version 7.0
Describe 'remote-gate local job folders' {
    BeforeAll {
        $script:Gate = Join-Path $PSScriptRoot '..\bin\remote-gate.ps1'
        $script:OldLocal = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
        $null = New-Item -ItemType Directory -Force $env:LOCALAPPDATA
        $script:Fake = Join-Path $TestDrive 'fake-gate.ps1'
        Set-Content -LiteralPath $script:Fake -Value @'
param([string]$To, [string]$Model, [string]$Effort, [string]$Dir,
    [string[]]$Files, [string]$Check, [switch]$Doc, [string]$BriefFile,
    [string]$Session, [int]$TimeoutMin, [int]$CheckTimeoutMin)
exit 0
'@
        $script:Repo = Join-Path $TestDrive 'repo'
        $null = New-Item -ItemType Directory -Force $script:Repo
        [IO.File]::WriteAllText((Join-Path $script:Repo 'a.txt'), "one`n")
        $null = git -C $script:Repo init -q 2>&1
        $null = git -C $script:Repo config core.autocrlf false
        $null = git -C $script:Repo -c user.name=t -c user.email=t@localhost add -A 2>&1
        $null = git -C $script:Repo -c user.name=t -c user.email=t@localhost commit -q -m first 2>&1
        $machine = @{ ssh = ''; kind = 'windows'; root = (Join-Path $TestDrive 'remote'); gate = $script:Fake; keepHours = 6 }
        $script:Cfg = Join-Path $TestDrive 'machines.json'
        @{ machines = @{ 'box-a' = $machine } } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $script:Cfg
        $script:Brief = Join-Path $TestDrive 'brief.md'
        Set-Content -LiteralPath $script:Brief -Value 'nothing to do'
        $script:Jobs = Join-Path $env:LOCALAPPDATA 'AIAgents\remote-gate\box-a'
    }
    AfterAll { $env:LOCALAPPDATA = $script:OldLocal }
    It 'reports aged job folders and markers without deleting them' {
        $long = [datetime]::UtcNow.AddHours(-7)
        foreach ($name in 'oldjob', 'newjob') {
            $null = New-Item -ItemType Directory -Force (Join-Path $script:Jobs "$name\out")
            Set-Content -LiteralPath (Join-Path $script:Jobs "$name\job.json") -Value '{}'
        }
        Set-Content -LiteralPath (Join-Path $script:Jobs 'oldjob.fresh') -Value ''
        Set-Content -LiteralPath (Join-Path $script:Jobs 'newjob.fresh') -Value ''
        Set-Content -LiteralPath (Join-Path $script:Jobs 'notes.txt') -Value 'kept'
        foreach ($name in 'oldjob', 'oldjob.fresh', 'notes.txt') {
            (Get-Item -LiteralPath (Join-Path $script:Jobs $name)).LastWriteTimeUtc = $long
        }
        $output = & pwsh -NoProfile -NonInteractive -File $script:Gate -To worker-a -Model model-a -Effort low `
            -Dir $script:Repo -Files 'a.txt' -Check 'exit 0' -BriefFile $script:Brief `
            -Machine box-a -ConfigPath $script:Cfg 2>&1
        ($output -join "
") | Should -Match 'control retention candidate:.*oldjob'
        Test-Path -LiteralPath (Join-Path $script:Jobs 'oldjob') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Jobs 'oldjob.fresh') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Jobs 'newjob\job.json') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Jobs 'newjob.fresh') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Jobs 'notes.txt') | Should -BeTrue
    }
}
