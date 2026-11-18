# Step 1 of the AI shell init (bin\aipwsh-profiles.ps1): the user's profiles load
# by default and are skipped only for a fresh start.
BeforeAll {
    $script:Helper = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin\aipwsh-profiles.ps1'
    $script:Init = Join-Path (Split-Path -Parent $PSScriptRoot) 'bin\aipwsh-init.ps1'
}

Describe 'AI shell profile step' {
    BeforeEach {
        $script:Dir = Join-Path ([IO.Path]::GetTempPath()) "aiagents-profile-test-$PID"
        New-Item -ItemType Directory -Force -Path $script:Dir | Out-Null
        $script:Files = foreach ($n in 'aa', 'ac', 'ua', 'uc') {
            $f = Join-Path $script:Dir "$n.ps1"
            Set-Content -LiteralPath $f -Value "`$global:AiProfileTestLoaded += @('$n')" -Encoding utf8
            $f
        }
        $global:AiProfileTestLoaded = @()
        $script:SavedSkip = $env:AIAGENTS_SKIP_PROFILE
        Remove-Item Env:\AIAGENTS_SKIP_PROFILE -ErrorAction SilentlyContinue
    }
    AfterEach {
        $env:AIAGENTS_SKIP_PROFILE = $script:SavedSkip
        Remove-Variable -Name AiProfileTestLoaded -Scope Global -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue
    }
    It 'loads all four profiles in order by default' {
        $PROFILE = [pscustomobject]@{ AllUsersAllHosts = $script:Files[0]; AllUsersCurrentHost = $script:Files[1]; CurrentUserAllHosts = $script:Files[2]; CurrentUserCurrentHost = $script:Files[3] }
        . $script:Helper
        $global:AiProfileTestLoaded | Should -Be @('aa', 'ac', 'ua', 'uc')
    }
    It 'skips every profile when AIAGENTS_SKIP_PROFILE=1' {
        $PROFILE = [pscustomobject]@{ AllUsersAllHosts = $script:Files[0]; AllUsersCurrentHost = $script:Files[1]; CurrentUserAllHosts = $script:Files[2]; CurrentUserCurrentHost = $script:Files[3] }
        $env:AIAGENTS_SKIP_PROFILE = '1'
        . $script:Helper
        @($global:AiProfileTestLoaded).Count | Should -Be 0
    }
    It 'skips every profile with the switch' {
        $PROFILE = [pscustomobject]@{ AllUsersAllHosts = $script:Files[0]; AllUsersCurrentHost = $script:Files[1]; CurrentUserAllHosts = $script:Files[2]; CurrentUserCurrentHost = $script:Files[3] }
        . $script:Helper -AiSkipProfile
        @($global:AiProfileTestLoaded).Count | Should -Be 0
    }
    It 'treats any other value as the default' {
        $PROFILE = [pscustomobject]@{ AllUsersAllHosts = $script:Files[0]; AllUsersCurrentHost = $null; CurrentUserAllHosts = $null; CurrentUserCurrentHost = $script:Files[3] }
        $env:AIAGENTS_SKIP_PROFILE = '0'
        . $script:Helper
        $global:AiProfileTestLoaded | Should -Be @('aa', 'uc')
    }
    It 'is the only thing the init gates on the switch' {
        $text = Get-Content -LiteralPath $script:Init -Raw
        $text | Should -Match '\[switch\]\$SkipProfile'
        $text | Should -Match "aipwsh-profiles\.ps1'\) -AiSkipProfile:\`$SkipProfile"
        # The rest of the init is not conditional on the skip.
        $code = @($text -split "`r?`n" | Where-Object { $_ -match 'SkipProfile' -and $_ -notmatch '^\s*#' })
        $code.Count | Should -Be 3   # the param, the step-1 dot-source, its variable cleanup
        $text | Should -Match 'ShellLifetime\]::Attach\(\)'
        $text | Should -Match "codex-launch\.ps1"
        $text | Should -Match 'Show-AiAgentsBanner -Full'
    }
}
