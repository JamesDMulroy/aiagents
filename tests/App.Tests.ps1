BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:SavedLocalAppData = $env:LOCALAPPDATA
    $script:SavedOwner = $env:AIAGENTS_OWNER_PID
    $script:SavedNoPanel = $env:AIAGENTS_NO_PANEL
    $script:SavedWtSession = $env:WT_SESSION
    $script:SavedAiTab = $env:AIAGENTS_TAB
    $env:LOCALAPPDATA = $TestDrive
    foreach ($file in 'agents.ps1','tab.ps1','schedule.ps1','cli.ps1') { . (Join-Path $script:Repo "src\$file") }
    $script:AiHome = $script:Repo
}
AfterAll {
    $env:LOCALAPPDATA = $script:SavedLocalAppData
    $env:AIAGENTS_OWNER_PID = $script:SavedOwner
    $env:AIAGENTS_NO_PANEL = $script:SavedNoPanel
    $env:WT_SESSION = $script:SavedWtSession
    $env:AIAGENTS_TAB = $script:SavedAiTab
}
Describe 'AI PowerShell app composition' {
    It 'preserves agent ancestry across more than forty intermediary shells' {
        $rows = @([pscustomobject]@{Pid=1;ParentPid=0;Depth=0;Name='claude.exe';Brand='claude';Label='claude';IsHelper=$false;Age=[TimeSpan]::Zero})
        foreach ($id in 2..52) {
            $rows += [pscustomobject]@{Pid=$id;ParentPid=($id-1);Depth=($id-1);Name='pwsh.exe';Brand=$null;Label='pwsh';IsHelper=$false;Age=[TimeSpan]::Zero}
        }
        $rows += [pscustomobject]@{Pid=53;ParentPid=52;Depth=52;Name='codex.exe';Brand='codex';Label='codex';IsHelper=$false;Age=[TimeSpan]::Zero}
        $rendered = _ai-chain-rows -Subtree $rows
        $rendered.Count | Should -Be 2
        (($rendered[1] | ForEach-Object t) -join '') | Should -Match ([regex]::Escape('`- '))
    }
    It 'keeps scheduled work due when its launcher fails' {
        Mock Get-AiJob { [pscustomobject]@{Id='test';Name='test';Type='once';NextRun=(Get-Date).AddSeconds(-1);Runs=0} }
        Mock _ai-job-pid-alive { $false }
        Mock _ai-job-is-ai { $false }
        Mock Invoke-AiJob { throw 'launch failed' }
        Mock _ai-job-advance { }
        Mock _ai-sched-log { }
        Invoke-AiScheduleTick
        Should -Invoke _ai-job-advance -Times 0 -Exactly
    }
    It 'keeps an unknown AI executable in the same tree as known providers' {
        $rows = @(
            [pscustomobject]@{Pid=101;Name='claude.exe';Brand='claude';Label='claude';IsHelper=$false},
            [pscustomobject]@{Pid=102;Name='codex.exe';Brand='codex';Label='codex';IsHelper=$false},
            [pscustomobject]@{Pid=103;Name='future-ai.exe';Brand=$null;Label='future-ai';IsHelper=$false},
            [pscustomobject]@{Pid=104;Name='conhost.exe';Brand=$null;Label='conhost';IsHelper=$false}
        )
        $nodes = _ai-command-chain -Subtree $rows
        $nodes[101] | Should -BeTrue
        $nodes[102] | Should -BeTrue
        $nodes[103] | Should -BeTrue
        $nodes[104] | Should -BeFalse
    }
    BeforeEach {
        $script:AiShellPanelOwner = 0
        $env:AIAGENTS_OWNER_PID = [string]$PID
        $env:AIAGENTS_NO_PANEL = $null
        $env:WT_SESSION = 'test-session'
        $env:AIAGENTS_TAB = '1'
        Mock Test-AiSilent { $false }
        Mock _ai-invoke-terminal-args { }
        Mock Get-Command { $null }
        Mock Get-Command { [pscustomobject]@{Source='wt.exe'} } -ParameterFilter { $Name -eq 'wt.exe' }
        Mock Get-Command { [pscustomobject]@{Source='node.exe'} } -ParameterFilter { $Name -eq 'node.exe' }
        Mock Get-Command { [pscustomobject]@{Source='pwsh.exe'} } -ParameterFilter { $Name -eq 'pwsh.exe' }
    }
    It 'creates only one compact native footer pane' {
        Mock _ai-footer-when-focused { }
        Initialize-AiShellPanel
        Initialize-AiShellPanel
        Should -Invoke _ai-footer-when-focused -Times 1 -Exactly -ParameterFilter { $Size -eq '0.20' -and $Panel -match 'footer-view\.cjs$' -and $TabPid -eq $PID -and $Node -match 'node\.exe$' }
    }
    It 'redraws the log pane when a worker or quota changes' {
        $root = [pscustomobject]@{Pid=101;Under=$null;TabPid=11;Brand='claude';Model='Opus';For='work';Orphan=$false}
        $worker = [pscustomobject]@{Pid=102;Under=[pscustomobject]@{Pid=101};TabPid=11;Brand='codex';Model='Astra';For='work';Orphan=$false}
        $usage = [pscustomobject]@{Subscriptions=@([pscustomobject]@{Provider='codex cj';SessionPct=$null;SessionLeft='';WeeklyPct=5;WeeklyLeft='7d';Active=$true;Pools=@()})}
        $first = _ai-panel-shape -Agents @($root) -UsageGrid $usage -Sessions @()
        $withWorker = _ai-panel-shape -Agents @($root,$worker) -UsageGrid $usage -Sessions @()
        $usage.Subscriptions[0].WeeklyPct = 6
        $withQuotaChange = _ai-panel-shape -Agents @($root,$worker) -UsageGrid $usage -Sessions @()
        $first | Should -Not -Be $withWorker
        $withWorker | Should -Not -Be $withQuotaChange
    }
    It 'sends split and focus commands through the current Terminal context' {
        $global:AiWtCalls = @()
        function global:wt.exe { $global:AiWtCalls += ,@($args); $global:LASTEXITCODE = 0 }
        try {
            Mock Start-Sleep { }
            _ai-split-current-pane -Executable 'wt.exe' -Size '0.20' -Pwsh 'pwsh.exe' -Panel 'panel.ps1' -TabColor '#A64444' -Profile 'AI PowerShell (Admin)'
            $global:AiWtCalls.Count | Should -Be 2
            ($global:AiWtCalls[0] -join ' ') | Should -Match '^-w 0 split-pane -H --size 0.20 --profile AI PowerShell \(Admin\) --tabColor #A64444 pwsh.exe -NoProfile -NoLogo -File panel.ps1$'
            ($global:AiWtCalls[1] -join ' ') | Should -Be '-w 0 move-focus up'
        } finally { Remove-Item function:wt.exe -ErrorAction SilentlyContinue; Remove-Variable AiWtCalls -Scope Global -ErrorAction SilentlyContinue }
    }
    It 'starts the top-anchored footer renderer in a pane' {
        $global:AiWtCalls = @()
        function global:wt.exe { $global:AiWtCalls += ,@($args); $global:LASTEXITCODE = 0 }
        try {
            Mock Start-Sleep { }
            _ai-split-current-pane -Executable 'wt.exe' -Size '0.20' -Node 'node.exe' -Panel 'footer-view.cjs' -TabPid 123 -TabColor '#A64444' -Profile 'AI PowerShell Footer (Admin)'
            ($global:AiWtCalls[0] -join ' ') | Should -Match 'split-pane -H --size 0.20 --profile AI PowerShell Footer \(Admin\) --tabColor #A64444 node.exe footer-view.cjs --tab-pid 123$'
        } finally { Remove-Item function:wt.exe -ErrorAction SilentlyContinue; Remove-Variable AiWtCalls -Scope Global -ErrorAction SilentlyContinue }
    }
    It 'does not create UI in a descendant that inherited the tab environment' {
        Mock _ai-footer-when-focused { }
        $env:AIAGENTS_OWNER_PID = [string]($PID + 1)
        Initialize-AiShellPanel
        Should -Invoke _ai-footer-when-focused -Times 0 -Exactly
    }
    It 'uses the existing terminal window for an explicit AI tab' {
        Mock _ai-is-elevated { $false }
        Start-AiShell -Name 'Any AI'
        Should -Invoke _ai-invoke-terminal-args -Times 1 -Exactly -ParameterFilter {
            ($Arguments -join ' ') -match '^-w 0 new-tab' -and ($Arguments -join ' ') -match 'aipwsh-init\.ps1' -and ($Arguments -join ' ') -match 'pwsh\.exe' -and ($Arguments -join ' ') -notmatch 'terminal-host\.cjs' -and
            ($Arguments -join ' ') -match '-NoPanel -TabToken ([0-9a-f]{32}) ; split-pane -H --size 0\.20 --profile AI PowerShell Footer( \(Admin\))? --tabColor #[0-9A-F]{6} .*node\.exe .*footer-view\.cjs --tab-token \1 ; move-focus up$'
        }
    }
    It 'selects the light-red Admin profile and the sudo-inline launcher for Admin' {
        Start-AiShell -Admin
        Should -Invoke _ai-invoke-terminal-args -Times 1 -Exactly -ParameterFilter {
            ($Arguments -join ' ') -match 'AI PowerShell \(Admin\).*--tabColor #E57373' -and ($Arguments -join ' ') -notmatch ' -Admin' -and
            ($Arguments -join ' ') -match 'aipwsh-admin\.ps1' -and ($Arguments -join ' ') -notmatch 'split-pane'
        }
    }
    It 'keeps an elevated shell in the Admin profile for a new tab' {
        Mock _ai-is-elevated { $true }
        Start-AiTab -Name 'Admin child'
        Should -Invoke _ai-invoke-terminal-args -Times 1 -Exactly -ParameterFilter {
            ($Arguments -join ' ') -match 'AI PowerShell \(Admin\)'
        }
    }
    It 'routes aitab through the same app entry point' {
        Mock Start-AiShell { }
        Start-AiTab -Name 'Codex session' -Launch cj
        Should -Invoke Start-AiShell -Times 1 -Exactly -ParameterFilter { $Name -eq 'Codex session' -and $Launch -eq 'cj' }
        Should -Invoke _ai-invoke-terminal-args -Times 0 -Exactly
    }
}
