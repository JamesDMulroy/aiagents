# Shared by Windows PowerShell, PowerShell 7, and both AI shell profiles.
# Account selection changes CODEX_HOME only. Launch in the caller's console.
# Codex's own approval and sandbox settings apply unless the account sets "unsafe": true.
function Get-CodexExePath {
    $root = Join-Path $env:APPDATA 'npm\node_modules\@openai\codex\node_modules\@openai'
    if (Test-Path -LiteralPath $root) {
        $hit = Get-ChildItem -LiteralPath $root -Directory | ForEach-Object {
            Get-ChildItem -Path (Join-Path $_.FullName 'vendor\*\bin\codex.exe') -File -ErrorAction SilentlyContinue
        } | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    $native = Get-Command codex.exe -CommandType Application -ErrorAction SilentlyContinue
    if ($native) { return $native.Source }
    throw 'Codex executable is missing from the installed package.'
}

function _codex-run {
    param([string]$CodexHome, [object[]]$CodexArgs = @(), [switch]$Unsafe)
    # Optional piece gate: blocks a headless `codex exec` started by an AI unless it came
    # through bin\piece.ps1. Only active when shims\ai_gate_check.py and python exist.
    $gateCheck = Join-Path $PSScriptRoot '..\shims\ai_gate_check.py'
    if ((Test-Path -LiteralPath $gateCheck) -and (Get-Command python -CommandType Application -ErrorAction SilentlyContinue)) {
        $global:LASTEXITCODE = 0
        & python -I $gateCheck codex @CodexArgs
        if ($LASTEXITCODE -eq 2) { $global:LASTEXITCODE = 2; return }
    }
    $savedHome = $env:CODEX_HOME
    try {
        $env:CODEX_HOME = $CodexHome
        $cwd = (Get-Location).ProviderPath
        if (-not $cwd) { throw 'Launch Codex from a filesystem directory.' }
        $hasDirectory = $false
        for ($i = 0; $i -lt $CodexArgs.Count; $i++) {
            $arg = [string]$CodexArgs[$i]
            if ($arg -cin @('-C', '--cd') -or $arg.StartsWith('--cd=')) { $hasDirectory = $true }
        }
        $defaults = @()
        # Approval/sandbox bypass is opt-in per account ("unsafe": true in the accounts file).
        if ($Unsafe -and $CodexArgs -notcontains '--dangerously-bypass-approvals-and-sandbox') {
            $defaults += '--dangerously-bypass-approvals-and-sandbox'
        }
        if (-not $hasDirectory) { $defaults += @('-C', $cwd) }
        # Directory trust is left to Codex's own prompt: this launcher never marks folders trusted.
        $exe = Get-CodexExePath
        if ($MyInvocation.ExpectingInput) { $input | & $exe @defaults @CodexArgs }
        else { & $exe @defaults @CodexArgs }
    } finally {
        if ($null -eq $savedHome) { Remove-Item Env:\CODEX_HOME -ErrorAction SilentlyContinue }
        else { $env:CODEX_HOME = $savedHome }
    }
}

# One launcher per configured codex-type account (src\accounts.ps1: app settings,
# then %LOCALAPPDATA%\AIAgents\accounts.json): `codex-<alias>` plus the alias
# itself, each pinning CODEX_HOME to that account's configDir. Discovered
# defaults are skipped and an alias never shadows the CLI's own name.
. (Join-Path $PSScriptRoot '..\src\accounts.ps1')
foreach ($account in @(Get-AiAccount -NoDiscovery)) {
    if ($account.Kind -ne 'codex' -or -not $account.ConfigDir -or $account.Alias -eq $account.Brand) { continue }
    if ($account.Alias -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') { continue }
    # Never shadow an existing command (git, ls, ...) with an alias from a data file.
    if (Get-Command $account.Alias -CommandType Application, Cmdlet, ExternalScript -ErrorAction SilentlyContinue) { continue }
    # A closure, not generated source: data from the accounts file never becomes code.
    # The runner is captured as a scriptblock so the closure works wherever this file was
    # dot-sourced (profile, module, test scope), not only at global scope.
    $fn = & {
        param($run, $d, $pre, $unsafe)
        { & $run -CodexHome $d -CodexArgs (@($pre) + @($args)) -Unsafe:$unsafe }.GetNewClosure()
    } ${function:_codex-run} $account.ConfigDir @($account.Args) ([bool]$account.Unsafe)
    Set-Item -Path "Function:global:codex-$($account.Alias)" -Value $fn
    Set-Alias -Name $account.Alias -Value "codex-$($account.Alias)" -Scope Global -Force
}
Remove-Variable account, fn -ErrorAction SilentlyContinue
