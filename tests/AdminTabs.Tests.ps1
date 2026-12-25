BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Saved = @{}
    foreach ($n in 'LOCALAPPDATA', 'WT_SESSION', 'WT_PROFILE_ID', 'AIAGENTS_TAB', 'AIAGENTS_OWNER_PID', 'AIAGENTS_NO_PANEL') { $script:Saved[$n] = [Environment]::GetEnvironmentVariable($n) }
    $env:LOCALAPPDATA = $TestDrive
    foreach ($file in 'agents.ps1','tab.ps1','schedule.ps1','cli.ps1') { . (Join-Path $script:Repo "src\$file") }
    $script:AiHome = $script:Repo
    $script:AdminGuid = '{a1a9e415-0000-4aa9-b100-a1a9e175ad00}'
    $script:NormalGuid = '{a1a9e415-0000-4aa9-b100-a1a9e175c0de}'
    # settings.json as Windows Terminal writes it: comments and trailing commas.
    $script:Settings = @"
{
    // global
    "defaultProfile": "$($script:NormalGuid)",
    "profiles": {
        "defaults": { "font": { "face": "Cascadia" } },
        "list": [
            { "name": "AI PowerShell", "guid": "$($script:NormalGuid)", "tabColor": "#00A899", "commandline": "C:\\x //not a comment" },
            { "name": "AI PowerShell (Admin)", "guid": "$($script:AdminGuid)", "tabColor": "#E57373", /* inline */ },
            { "name": "Plain", "guid": "{11111111-1111-1111-1111-111111111111}" },
        ]
    }
}
"@
}
AfterAll { foreach ($n in $script:Saved.Keys) { [Environment]::SetEnvironmentVariable($n, $script:Saved[$n]) } }

Describe 'footer colour follows the launching profile' {
    It 'admin profile -> light red and the admin footer profile, even when the shell is not elevated' {
        $s = _ai-footer-style -ProfileId $script:AdminGuid -SettingsText $script:Settings -IsElevated $false
        $s.TabColor | Should -Be '#E57373'
        $s.Profile | Should -Be 'AI PowerShell Footer (Admin)'
    }
    It 'normal profile -> teal and the normal footer profile, even when the shell is elevated' {
        $s = _ai-footer-style -ProfileId $script:NormalGuid.ToUpper() -SettingsText $script:Settings -IsElevated $true
        $s.TabColor | Should -Be '#00A899'
        $s.Profile | Should -Be 'AI PowerShell Footer'
    }
    It 'unknown profile -> no tab colour' {
        $s = _ai-footer-style -ProfileId '{22222222-2222-2222-2222-222222222222}' -SettingsText $script:Settings -IsElevated $true
        $s.TabColor | Should -BeNullOrEmpty
        $s.Profile | Should -Be 'AI PowerShell Footer'
    }
    It 'known profile without a tabColor -> no tab colour' {
        (_ai-footer-style -ProfileId '{11111111-1111-1111-1111-111111111111}' -SettingsText $script:Settings -IsElevated $false).TabColor | Should -BeNullOrEmpty
    }
    It 'unreadable settings -> elevation decides' {
        (_ai-footer-style -ProfileId $script:NormalGuid -SettingsText $null -IsElevated $true).TabColor | Should -Be '#E57373'
        (_ai-footer-style -ProfileId $script:NormalGuid -SettingsText '{ not json' -IsElevated $false).Profile | Should -Be 'AI PowerShell Footer'
        (_ai-footer-style -ProfileId '' -SettingsText $script:Settings -IsElevated $false).TabColor | Should -Be '#00A899'
    }
    It 'strips comments but not // inside strings' {
        $j = (_ai-json-strip-comments $script:Settings) | ConvertFrom-Json
        $j.profiles.list[0].commandline | Should -Match '//not a comment'
    }
    It 'Initialize-AiShellPanel requests the footer in the profile colour' {
        $dir = Join-Path $TestDrive 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState'
        New-Item -ItemType Directory -Force $dir | Out-Null
        Set-Content (Join-Path $dir 'settings.json') $script:Settings
        $env:WT_SESSION = 's'; $env:AIAGENTS_TAB = '1'; $env:AIAGENTS_OWNER_PID = [string]$PID; $env:AIAGENTS_NO_PANEL = $null
        $env:WT_PROFILE_ID = $script:AdminGuid
        $script:AiShellPanelOwner = 0
        Mock Get-Command { [pscustomobject]@{ Source = $Name } }
        Mock Get-Command { [pscustomobject]@{Source='wt.exe'} } -ParameterFilter { $Name -eq 'wt.exe' }
        Mock _ai-is-elevated { $false }
        Mock _ai-footer-when-focused { }
        Initialize-AiShellPanel
        Should -Invoke _ai-footer-when-focused -Times 1 -Exactly -ParameterFilter { $TabColor -eq '#E57373' -and $Profile -eq 'AI PowerShell Footer (Admin)' -and $TabPid -eq $PID }
        $script:AiShellPanelOwner = 0
        $env:WT_PROFILE_ID = '{22222222-2222-2222-2222-222222222222}'
        Initialize-AiShellPanel
        Should -Invoke _ai-footer-when-focused -Times 1 -Exactly -ParameterFilter { -not $TabColor -and $Profile -eq 'AI PowerShell Footer' }
    }
    It 'split-pane uses --tab-token for a token and omits --tabColor when none is given' {
        $global:AiWtCalls = @()
        function global:wt.exe { $global:AiWtCalls += ,@($args); $global:LASTEXITCODE = 0 }
        try {
            Mock Start-Sleep { }
            _ai-split-current-pane -Executable 'wt.exe' -Size '0.20' -Node 'node.exe' -Panel 'footer-view.cjs' -TabToken ('a' * 32) -Profile 'AI PowerShell Footer (Admin)' -TabColor '#E57373'
            ($global:AiWtCalls[0] -join ' ') | Should -Be ('-w 0 split-pane -H --size 0.20 --profile AI PowerShell Footer (Admin) --tabColor #E57373 node.exe footer-view.cjs --tab-token ' + ('a' * 32))
            $global:AiWtCalls = @()
            _ai-split-current-pane -Executable 'wt.exe' -Size '0.20' -Node 'node.exe' -Panel 'footer-view.cjs' -TabPid 5 -Profile 'AI PowerShell Footer'
            ($global:AiWtCalls[0] -join ' ') | Should -Be '-w 0 split-pane -H --size 0.20 --profile AI PowerShell Footer node.exe footer-view.cjs --tab-pid 5'
        } finally { Remove-Item function:wt.exe -ErrorAction SilentlyContinue; Remove-Variable AiWtCalls -Scope Global -ErrorAction SilentlyContinue }
    }
}

Describe 'admin tab launcher (sudo inline)' {
    BeforeEach {
        $script:FakeSudo = Join-Path $TestDrive 'sudo.exe'
        Set-Content $script:FakeSudo 'x'
    }
    It 'asks for the footer by token, then runs the exact sudo/init command and returns its exit code' {
        $script:Seen = $null
        Mock Initialize-AiShellPanel { $script:Seen = @{ Token = $TabToken; Admin = [bool]$Admin } }
        Mock _ai-invoke-sudo { $script:SudoCall = @{ Sudo = $Sudo; Args = $Arguments }; 7 }
        $saved = $env:WT_SESSION, $env:WT_PROFILE_ID
        $env:WT_SESSION = '11111111-2222-3333-4444-555555555555'; $env:WT_PROFILE_ID = '{a1a9e415-0000-4aa9-b100-a1a9e175ad00}'
        try { $code = Start-AiAdminShell -Sudo $script:FakeSudo -LaunchB64 'QUJD' }
        finally { $env:WT_SESSION, $env:WT_PROFILE_ID = $saved }
        $code | Should -Be 7
        $script:Seen.Admin | Should -BeTrue
        $script:Seen.Token | Should -Match '^[0-9a-f]{32}$'
        $pwsh = (Get-Command pwsh.exe -CommandType Application).Source
        $expected = @('--inline', $pwsh, '-NoProfile', '-NoLogo', '-NoExit', '-File', (Join-Path $script:Repo 'bin\aipwsh-init.ps1'), '-NoPanel', '-TabToken', $script:Seen.Token, '-LaunchB64', 'QUJD',
            '-WtSession', '11111111-2222-3333-4444-555555555555', '-WtProfileId', '{a1a9e415-0000-4aa9-b100-a1a9e175ad00}')
        $script:SudoCall.Sudo | Should -Be $script:FakeSudo
        ($script:SudoCall.Args -join '|') | Should -Be ($expected -join '|')
    }
    It 'the footer is requested before sudo runs' {
        $script:Order = @()
        Mock Initialize-AiShellPanel { $script:Order += 'footer' }
        Mock _ai-invoke-sudo { $script:Order += 'sudo'; 0 }
        (Start-AiAdminShell -Sudo $script:FakeSudo) | Should -Be 0
        $script:Order -join ',' | Should -Be 'footer,sudo'
    }
    It 'a missing sudo.exe is a clear non-zero exit with no footer and no launch' {
        Mock Initialize-AiShellPanel { }
        Mock _ai-invoke-sudo { 0 }
        (Start-AiAdminShell -Sudo (Join-Path $TestDrive 'nope\sudo.exe')) | Should -Be 1
        Should -Invoke Initialize-AiShellPanel -Times 0 -Exactly
        Should -Invoke _ai-invoke-sudo -Times 0 -Exactly
    }
    It 'Initialize-AiShellPanel with a token asks for a token footer without being the tab shell' {
        $env:WT_SESSION = 's'; $env:AIAGENTS_TAB = $null; $env:AIAGENTS_OWNER_PID = $null; $env:AIAGENTS_NO_PANEL = $null
        $env:WT_PROFILE_ID = $script:AdminGuid
        $script:AiShellPanelOwner = 0
        Mock Get-Command { [pscustomobject]@{ Source = $Name } }
        Mock Get-Command { [pscustomobject]@{Source='wt.exe'} } -ParameterFilter { $Name -eq 'wt.exe' }
        Mock _ai-footer-when-focused { }
        Initialize-AiShellPanel -TabToken ('b' * 32) -Admin
        Should -Invoke _ai-footer-when-focused -Times 1 -Exactly -ParameterFilter { $TabToken -eq ('b' * 32) -and -not $TabPid -and $Profile -eq 'AI PowerShell Footer (Admin)' -and $TabColor -eq '#E57373' }
    }
}

Describe 'tab token file' {
    It 'records this process and reads back as the live owner' {
        $t = 'c' * 32
        Write-AiTabTokenFile -Token $t
        $f = Join-Path $TestDrive "AIAgents\tabs\token-$t.json"
        $j = Get-Content $f -Raw | ConvertFrom-Json
        $j.Pid | Should -Be $PID
        $j.Start | Should -Not -BeNullOrEmpty
        $j.Elevated | Should -BeOfType [bool]
        $o = Read-AiTabTokenFile -Token $t
        $o.Pid | Should -Be $PID
        $o.Start | Should -Be (_ai-process-created $PID)
    }
    It 'rejects a file whose start time does not match (reused PID)' {
        $t = 'd' * 32
        Write-AiTabTokenFile -Token $t
        $f = Join-Path $TestDrive "AIAgents\tabs\token-$t.json"
        $j = Get-Content $f -Raw | ConvertFrom-Json
        $j.Start = '2001-01-01T00:00:00.0000000Z'
        $j | ConvertTo-Json | Set-Content $f
        Read-AiTabTokenFile -Token $t | Should -BeNullOrEmpty
    }
    It 'removes stale files of dead processes when writing' {
        $dir = Join-Path $TestDrive 'AIAgents\tabs'
        New-Item -ItemType Directory -Force $dir | Out-Null
        $stale = Join-Path $dir ('token-' + ('e' * 32) + '.json')
        '{"Pid":2147483000,"Start":"x","Elevated":false}' | Set-Content $stale
        Write-AiTabTokenFile -Token ('f' * 32)
        Test-Path $stale | Should -BeFalse
    }
    It 'returns nothing for an unknown token' { Read-AiTabTokenFile -Token ('9' * 32) | Should -BeNullOrEmpty }
}

Describe 'footer owner resolution' {
    It 'takes the token file first' {
        Mock Read-AiTabTokenFile { [pscustomobject]@{ Pid = 42; Start = 's' } }
        Mock Get-CimInstance { throw 'CIM must not be needed' }
        (Resolve-AiTabOwner -Token ('1' * 32) -TimeoutSec 5).Pid | Should -Be 42
    }
    It 'falls back to the owner command line' {
        $t = '2' * 32
        Mock Read-AiTabTokenFile { $null }
        Mock Get-CimInstance { [pscustomobject]@{ ProcessId = 77; CreationDate = [datetime]'2026-10-14T01:02:03Z'; CommandLine = "pwsh.exe -File x\aipwsh-init.ps1 -NoPanel -TabToken $t" } }
        $o = Resolve-AiTabOwner -Token $t -TimeoutSec 5
        $o.Pid | Should -Be 77
        $o.Start | Should -Not -BeNullOrEmpty
    }
    It 'gives up after the timeout so the footer pane closes' {
        Mock Read-AiTabTokenFile { $null }
        Mock Get-CimInstance { @() }
        Resolve-AiTabOwner -Token ('3' * 32) -TimeoutSec 0 | Should -BeNullOrEmpty
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Resolve-AiTabOwner -Token ('3' * 32) -TimeoutSec 1 -PollMs 20 | Should -BeNullOrEmpty
        $sw.Elapsed.TotalSeconds | Should -BeGreaterOrEqual 0.9
    }
    It 'footer-feed takes an injectable give-up time, defaulting to 90 s' {
        $text = Get-Content (Join-Path $script:Repo 'bin\footer-feed.ps1') -Raw
        $text | Should -Match '\[int\]\$GiveUpSeconds = 90'
        $text | Should -Match 'Resolve-AiTabOwner -Token \$TabToken -TimeoutSec \$GiveUpSeconds'
    }
}
