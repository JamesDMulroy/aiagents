BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\accounts.ps1')
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\settings.ps1')
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\usage.ps1')
    function New-TestAccounts {
        param([switch]$IncludeOpenCode)
        @(
            _ai-acct-new -Source local -Raw ([pscustomobject]@{ alias = 'ca'; name = 'Alpha'; command = 'claude'; configDir = '%USERPROFILE%\.claude'; id = 'alpha'; match = @('alpha.example', 'old-alpha'); pools = @('Fable') })
            _ai-acct-new -Source local -Raw ([pscustomobject]@{ alias = 'cb'; command = 'claude'; configDir = '%TEMP%\.claude-beta'; id = 'beta'; pools = @('Fable') })
            _ai-acct-new -Source local -Raw ([pscustomobject]@{ alias = 'xa'; command = 'codex'; configDir = '%TEMP%\.codex-a'; label = 'codex xa'; pools = @('gpt-reserve') })
            _ai-acct-new -Source local -Raw ([pscustomobject]@{ alias = 'gm'; name = 'Gem'; command = 'gemini'; envVar = 'GEMINI_HOME'; configDir = '%TEMP%\.gemini' })
            if ($IncludeOpenCode) {
                _ai-acct-new -Source local -Raw ([pscustomobject]@{ alias = 'oc'; command = 'opencode'; configDir = (Join-Path $TestDrive 'opencode'); id = 'opencode' })
                _ai-acct-new -Source local -Raw ([pscustomobject]@{ alias = 'foo'; command = 'foo'; configDir = (Join-Path $TestDrive 'foo'); id = 'foo' })
            }
        )
    }
}

Describe 'Usage grid completeness' {
    It 'keeps missing windows and model pools visibly unknown while preserving reported reserve' {
        Mock Get-AiAccount { New-TestAccounts }
        Mock Get-AiSubscriptions { @('claude alpha', 'claude beta', 'codex xa', 'gemini gm') }
        Mock Get-AiUsage {
            @(
                [pscustomobject]@{Provider='claude alpha';Pool='claude';UsedPct=94;Window='weekly';ResetsAt=$null;AgeSec=0},
                [pscustomobject]@{Provider='codex xa';Pool='codex';UsedPct=5;Window='weekly';ResetsAt=$null;AgeSec=0},
                [pscustomobject]@{Provider='codex xa';Pool='gpt-reserve';UsedPct=0;Window='weekly';ResetsAt=$null;AgeSec=0}
            )
        }
        $grid = Get-AiUsageGrid
        $alpha = $grid.Subscriptions | Where-Object Provider -eq 'claude alpha'
        $xa = $grid.Subscriptions | Where-Object Provider -eq 'codex xa'
        $beta = $grid.Subscriptions | Where-Object Provider -eq 'claude beta'
        $gem = $grid.Subscriptions | Where-Object Provider -eq 'gemini gm'
        $alpha.SessionPct | Should -BeNullOrEmpty
        $alpha.WeeklyPct | Should -Be 94
        ($alpha.Pools | Where-Object Name -eq 'Fable').Pct | Should -BeNullOrEmpty
        ($beta.Pools | Where-Object Name -eq 'Fable').Note | Should -Be 'not reported'
        ($xa.Pools | Where-Object Name -eq 'gpt-reserve').Pct | Should -Be 0
        $gem.NoReader | Should -BeTrue
    }
}

Describe 'Retired accounts stay gone' {
    It 'ignores a removed claude account in subscriptions.json and in a stale usage cache' {
        Mock Get-AiAccount { New-TestAccounts }
        $seed = @((New-TestAccounts) | ForEach-Object { $_.Provider })
        _ai-subs-allowed 'copilot' $seed | Should -BeTrue
        _ai-subs-allowed 'claude alpha' $seed | Should -BeTrue
        _ai-subs-allowed 'claude cbo' $seed | Should -BeFalse
        _ai-subs-allowed 'claude retiredfixture' $seed | Should -BeFalse
        $env:LOCALAPPDATA_SAVE = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $TestDrive
            New-Item -ItemType Directory -Force (Join-Path $TestDrive 'AIAgents') | Out-Null
            '{"At":"2026-11-11T20:41:15","account":"retiredfixture","email":"","rate_limits":{"seven_day":{"used_percentage":100,"resets_at":1794697200}}}' |
                Set-Content -LiteralPath (Join-Path $TestDrive 'AIAgents\usage-claude-retiredfixture.json')
            @(Get-ClaudeUsage) | Where-Object { "$($_.Provider)" -match 'retiredfixture' } | Should -BeNullOrEmpty
        } finally { $env:LOCALAPPDATA = $env:LOCALAPPDATA_SAVE; Remove-Item Env:\LOCALAPPDATA_SAVE }
    }
}

Describe 'Account data' {
    It 'recognises OpenCode accounts by command while keeping unknown commands as other' {
        Mock Get-AiAccount { New-TestAccounts -IncludeOpenCode }
        $accounts = @(Get-AiAccount)
        $openCode = $accounts | Where-Object Alias -eq 'oc'
        $unknown = $accounts | Where-Object Alias -eq 'foo'
        $openCode.Kind | Should -Be 'opencode'
        $unknown.Kind | Should -Be 'other'
    }
    It 'maps a configured Claude account to its display label' {
        $env:AIAGENTS_CLAUDE_ACCOUNT_LABELS = '{"alpha":"ca"}'
        try {
            _ai-claude-display-label 'claude alpha' | Should -Be 'claude ca'
            _ai-claude-display-label 'claude other' | Should -Be 'claude other'
        } finally {
            Remove-Item Env:\AIAGENTS_CLAUDE_ACCOUNT_LABELS -ErrorAction SilentlyContinue
        }
    }
    It 'derives provider, display and kind from the data alone' {
        $a = New-TestAccounts
        ($a | Where-Object Alias -eq 'ca').Provider | Should -Be 'claude alpha'
        ($a | Where-Object Alias -eq 'ca').Display | Should -Be 'ca (Alpha)'
        ($a | Where-Object Alias -eq 'xa').Display | Should -Be 'codex xa'
        ($a | Where-Object Alias -eq 'gm').Kind | Should -Be 'other'
        ($a | Where-Object Alias -eq 'cb').EnvVar | Should -Be 'CLAUDE_CONFIG_DIR'
        ($a | Where-Object Alias -eq 'cb').ConfigDir | Should -Not -Match '%'
    }
    It 'canonicalises status-line tags by id, email, match entry and the default dir' {
        $a = New-TestAccounts
        Resolve-AiClaudeAccount -Tag 'beta' -Email '' -Accounts $a | Should -Be 'beta'
        Resolve-AiClaudeAccount -Tag 'whatever' -Email 'me@alpha.example' -Accounts $a | Should -Be 'alpha'
        Resolve-AiClaudeAccount -Tag 'old-alpha' -Email '' -Accounts $a | Should -Be 'alpha'
        Resolve-AiClaudeAccount -Tag 'default' -Email '' -Accounts $a | Should -Be 'alpha'
        Resolve-AiClaudeAccount -Tag 'stranger' -Email '' -Accounts $a | Should -Be 'stranger'
    }
    It 'resolves an empty configDir to the CLI default and folds it into an explicit account for that folder' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) "aiagents-dedupe-test-$PID"
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $saved = $env:AIPWSH_SETTINGS, $env:AIAGENTS_ACCOUNTS, $env:CLAUDE_CONFIG_DIR, $env:CODEX_HOME
        try {
            Remove-Item Env:\CLAUDE_CONFIG_DIR, Env:\CODEX_HOME -ErrorAction SilentlyContinue
            @{ accounts = @(
                @{ alias = 'cl'; name = 'Claude Code'; command = 'claude'; configDir = '' }
                @{ alias = 'cx'; name = 'Codex'; command = 'codex'; configDir = '' }
                @{ alias = 'k9'; command = 'kimi'; configDir = '' }
            ) } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dir 'settings.json') -Encoding utf8
            @(@{ alias = 'ca'; name = 'Alpha'; command = 'claude'; configDir = '%USERPROFILE%\.CLAUDE'; id = 'alpha' }) |
                ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dir 'accounts.json') -Encoding utf8
            $env:AIPWSH_SETTINGS = Join-Path $dir 'settings.json'
            $env:AIAGENTS_ACCOUNTS = Join-Path $dir 'accounts.json'
            $got = @(Get-AiAccount -NoDiscovery)
            $got.Alias | Should -Be @('ca', 'cx', 'k9')
            ($got | Where-Object Alias -eq 'ca').Display | Should -Be 'ca (Alpha)'
            ($got | Where-Object Alias -eq 'ca').Aliases | Should -Contain 'cl'
            ($got | Where-Object Alias -eq 'cx').ConfigDir | Should -Be (Join-Path $env:USERPROFILE '.codex')
            $env:CODEX_HOME = Join-Path $dir 'codex-home'
            (@(Get-AiAccount -NoDiscovery) | Where-Object Alias -eq 'cx').ConfigDir | Should -Be $env:CODEX_HOME
        } finally {
            $env:AIPWSH_SETTINGS, $env:AIAGENTS_ACCOUNTS, $env:CLAUDE_CONFIG_DIR, $env:CODEX_HOME = $saved
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    It 'reads app settings before the local file and lets the first source win per alias' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) "aiagents-acct-test-$PID"
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        $saved = $env:AIPWSH_SETTINGS, $env:AIAGENTS_ACCOUNTS
        try {
            @{ theme = 'x'; accounts = @(@{ alias = 'k1'; name = 'App'; command = 'kimi'; envVar = 'KIMI_HOME'; configDir = '%TEMP%\k1' }) } |
                ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dir 'settings.json') -Encoding utf8
            @(@{ alias = 'k1'; name = 'Local'; command = 'kimi' }, @{ alias = 'k2'; command = 'codex'; configDir = '%TEMP%\k2' }) |
                ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $dir 'accounts.json') -Encoding utf8
            $env:AIPWSH_SETTINGS = Join-Path $dir 'settings.json'
            $env:AIAGENTS_ACCOUNTS = Join-Path $dir 'accounts.json'
            $got = @(Get-AiAccount -NoDiscovery)
            $got.Alias | Should -Be @('k1', 'k2')
            $got[0].Name | Should -Be 'App'
            $got[0].Source | Should -Be 'app'
            $got[1].Kind | Should -Be 'codex'
        } finally {
            $env:AIPWSH_SETTINGS, $env:AIAGENTS_ACCOUNTS = $saved
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
