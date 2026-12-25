#requires -Version 7.0

Describe 'aipwsh profile loading gaps' {
    BeforeAll {
        $path = Join-Path $PSScriptRoot '..\bin\aipwsh-profiles.ps1'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        if ($errors) { throw 'bin/aipwsh-profiles.ps1 did not parse.' }
        $script:profileScript = [scriptblock]::Create($ast.Extent.Text)

        $script:tempRoot = Join-Path $PSScriptRoot ('..\.tmp\aipwsh-profiles-gap-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:tempRoot -Force | Out-Null
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:tempRoot) {
            Remove-Item -LiteralPath $script:tempRoot -Recurse -Force
        }
    }

    It 'loads an existing profile from the plain first slot' {
        $profilePath = Join-Path $script:tempRoot 'plain.ps1'
        Set-Content -LiteralPath $profilePath -Value '$global:AipwshProfilesGapPlain = ''loaded''' -NoNewline
        $PROFILE = [pscustomobject]@{
            AllUsersAllHosts = $profilePath
            AllUsersCurrentHost = ''
            CurrentUserAllHosts = ''
            CurrentUserCurrentHost = ''
        }
        Remove-Item Env:AIAGENTS_SKIP_PROFILE -ErrorAction SilentlyContinue

        & $script:profileScript

        $global:AipwshProfilesGapPlain | Should -Be 'loaded'
        Remove-Variable AipwshProfilesGapPlain -Scope Global -ErrorAction SilentlyContinue
    }

    It 'ignores an empty profile slot' {
        $PROFILE = [pscustomobject]@{
            AllUsersAllHosts = ''
            AllUsersCurrentHost = $null
            CurrentUserAllHosts = ''
            CurrentUserCurrentHost = $null
        }
        Remove-Item Env:AIAGENTS_SKIP_PROFILE -ErrorAction SilentlyContinue

        { & $script:profileScript } | Should -Not -Throw
    }

    It 'skips all profile slots at the exact environment boundary value 1' {
        $profilePath = Join-Path $script:tempRoot 'boundary.ps1'
        Set-Content -LiteralPath $profilePath -Value '$global:AipwshProfilesGapBoundary = ''loaded''' -NoNewline
        $PROFILE = [pscustomobject]@{
            AllUsersAllHosts = $profilePath
            AllUsersCurrentHost = ''
            CurrentUserAllHosts = ''
            CurrentUserCurrentHost = ''
        }
        $env:AIAGENTS_SKIP_PROFILE = '1'

        & $script:profileScript

        Get-Variable AipwshProfilesGapBoundary -Scope Global -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Remove-Item Env:AIAGENTS_SKIP_PROFILE -ErrorAction SilentlyContinue
    }

    It 'turns a bad profile into the documented warning message' {
        $profilePath = Join-Path $script:tempRoot 'bad.ps1'
        Set-Content -LiteralPath $profilePath -Value 'throw ''bad profile''' -NoNewline
        $PROFILE = [pscustomobject]@{
            AllUsersAllHosts = $profilePath
            AllUsersCurrentHost = ''
            CurrentUserAllHosts = ''
            CurrentUserCurrentHost = ''
        }
        Remove-Item Env:AIAGENTS_SKIP_PROFILE -ErrorAction SilentlyContinue

        $warning = & $script:profileScript 3>&1

        $warning | Should -Match 'AI PowerShell profile failed'
        $warning | Should -Match 'bad profile'
    }
}
