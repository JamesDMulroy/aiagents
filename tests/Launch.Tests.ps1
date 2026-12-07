# Regression coverage for the same-console launch and provider-neutral status.
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    # Launchers come from account data, so the test supplies its own.
    $script:SavedAccounts = $env:AIAGENTS_ACCOUNTS; $script:SavedSettings = $env:AIPWSH_SETTINGS
    $script:AccountsFile = Join-Path ([IO.Path]::GetTempPath()) "aiagents-test-accounts-$PID.json"
    $script:HomeA = Join-Path $env:USERPROFILE '.codex-test-a'
    $script:HomeB = Join-Path $env:USERPROFILE '.codex-test-b'
    @{ accounts = @(
        @{ alias = 'ta'; command = 'codex'; envVar = 'CODEX_HOME'; configDir = '%USERPROFILE%\.codex-test-a' }
        @{ alias = 'tb'; command = 'codex'; envVar = 'CODEX_HOME'; configDir = '%USERPROFILE%\.codex-test-b' }
    ) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:AccountsFile -Encoding utf8
    $env:AIAGENTS_ACCOUNTS = $script:AccountsFile
    $env:AIPWSH_SETTINGS = Join-Path ([IO.Path]::GetTempPath()) "aiagents-test-no-settings-$PID.json"
    . (Join-Path $script:Repo 'bin\codex-launch.ps1')
    . (Join-Path $script:Repo 'src\tab.ps1')
    . (Join-Path $script:Repo 'src\schedule.ps1')
    function Capture-Codex { $script:Captured = @($args); $script:CapturedHome = $env:CODEX_HOME }
    function Get-AiAgent { param([switch]$Cached) }
    function Get-AiUsage { }
}
AfterAll {
    Remove-Item -LiteralPath $script:AccountsFile -Force -ErrorAction SilentlyContinue
    $env:AIAGENTS_ACCOUNTS = $script:SavedAccounts; $env:AIPWSH_SETTINGS = $script:SavedSettings
}

Describe 'Codex aliases' {
    BeforeEach {
        Mock Get-CodexExePath { 'Capture-Codex' }
        $script:SavedCwd = (Get-Location).Path
        $script:SavedHome = $env:CODEX_HOME
        $script:HadSilent = Test-Path Env:AIAGENTS_SILENT
        $script:SavedSilent = $env:AIAGENTS_SILENT
        Remove-Item Env:AIAGENTS_SILENT -ErrorAction SilentlyContinue
    }
    AfterEach {
        $env:CODEX_HOME = $script:SavedHome
        if ($script:HadSilent) {
            $env:AIAGENTS_SILENT = $script:SavedSilent
        } else {
            Remove-Item Env:AIAGENTS_SILENT -ErrorAction SilentlyContinue
        }
    }
    It 'preserves cwd and restores the original account home' {
        $env:CODEX_HOME = 'previous-home'
        codex-ta
        (Get-Location).Path | Should -Be $script:SavedCwd
        $env:CODEX_HOME | Should -Be 'previous-home'
        $script:CapturedHome | Should -Be $script:HomeA
    }
    It 'uses identical launch options for both quota homes' {
        codex-ta
        $firstArgs = $script:Captured -join '|'
        codex-tb
        ($script:Captured -join '|') | Should -Be $firstArgs
        $script:CapturedHome | Should -Be $script:HomeB
    }
    It 'bypasses approvals and hooks, keeps one server in the current process, and omits missing drives' {
        codex-ta
        $script:Captured | Should -Contain '--dangerously-bypass-approvals-and-sandbox'
        $script:Captured | Should -Contain '--dangerously-bypass-hook-trust'
        $script:Captured | Should -Contain '--no-daemon'
        $script:Captured | Should -Not -Contain '--add-dir'
        ($script:Captured -join ' ') | Should -Match 'trust_level="trusted"'
    }
    It 'forwards an explicit cwd once, including spaces' {
        codex-tb -C 'C:\Work\directory with spaces' --no-daemon
        @($script:Captured | Where-Object { $_ -ceq '-C' }).Count | Should -Be 1
        @($script:Captured | Where-Object { $_ -eq '--no-daemon' }).Count | Should -Be 1
        $script:Captured | Should -Contain 'C:\Work\directory with spaces'
        (Get-Location).Path | Should -Be $script:SavedCwd
    }
    It 'restores the home even when executable resolution fails' {
        Mock Get-CodexExePath { throw 'missing executable' }
        $env:CODEX_HOME = 'keep-me'
        { codex-tb } | Should -Throw '*missing executable*'
        $env:CODEX_HOME | Should -Be 'keep-me'
    }
    It 'does not confuse lowercase config -c with uppercase directory -C' {
        codex-ta -c 'model="test-model"'
        @($script:Captured | Where-Object { $_ -ceq '-C' }).Count | Should -Be 1
        $script:Captured | Should -Contain 'model="test-model"'
        $script:Captured | Should -Contain $script:SavedCwd
    }
}

Describe 'No implicit UI launches' {
    BeforeEach {
        Mock Start-Process { throw 'Unexpected process launch' }
        Mock Get-CimInstance { throw 'Unexpected process discovery' }
    }
    It 'does not discover or launch anything outside Windows Terminal, even with legacy autopanel settings' {
        $savedAutoPanel = $env:AIAGENTS_AUTOPANEL
        $savedWtSession = $env:WT_SESSION
        try {
            Remove-Item Env:WT_SESSION -ErrorAction SilentlyContinue
            $env:AIAGENTS_AUTOPANEL = '1'
            Start-AiPanelHere 3>$null
            Should -Invoke Start-Process -Times 0 -Exactly
            Should -Invoke Get-CimInstance -Times 0 -Exactly
        } finally {
            if ($null -ne $savedAutoPanel) { $env:AIAGENTS_AUTOPANEL = $savedAutoPanel } else { Remove-Item Env:AIAGENTS_AUTOPANEL -ErrorAction SilentlyContinue }
            if ($null -ne $savedWtSession) { $env:WT_SESSION = $savedWtSession } else { Remove-Item Env:WT_SESSION -ErrorAction SilentlyContinue }
        }
    }
    It 'does not wrap provider commands or create their UI at hook registration' {
        $before = (Get-Command _codex-run).Definition
        Register-AiLaunchHook -Function _codex-run -Command codex,claude,gemini
        (Get-Command _codex-run).Definition | Should -Be $before
        Should -Invoke Start-Process -Times 0 -Exactly
    }
    It 'keeps a legacy generated proxy transparent to arguments' {
        function Target-Cli { $script:ProxyArgs = @($args) }
        Mock Start-AiPanelHere { throw 'Implicit panel launch' }
        $proxy = [scriptblock]::Create((_ai-launch-proxy-text -Name fake -Original Target-Cli))
        & $proxy 'argument with spaces' '--model' 'any-provider'
        $script:ProxyArgs.Count | Should -Be 3
        $script:ProxyArgs[0] | Should -Be 'argument with spaces'
        Should -Invoke Start-AiPanelHere -Times 0 -Exactly
    }
    It 'does not initialize the fork UI in a worker process' {
        $saved = $env:AIAGENTS_SILENT
        $before = $env:AIAGENTS_OWNER_PID
        try {
            $env:AIAGENTS_SILENT = '1'
            . (Join-Path $script:Repo 'bin\aipwsh-init.ps1')
            $env:AIAGENTS_OWNER_PID | Should -Be $before
            Should -Invoke Start-Process -Times 0 -Exactly
        } finally { $env:AIAGENTS_SILENT = $saved }
    }
}
