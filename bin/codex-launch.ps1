# Shared by Windows PowerShell, PowerShell 7, and both AI shell profiles.
# Account selection changes CODEX_HOME only. Launch in the caller's console.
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

<#
.SYNOPSIS
Runs one native executable without a shell or visible console window.

.DESCRIPTION
Starts FilePath directly with inherited environment variables and exact
ArgumentList entries. Standard input, output, and error are redirected. Both
output transfers start before input is written or the owned child is waited on,
and the child is closed before transfer collection if startup or transfer
handling fails. The caller's console receives stdout and stderr as raw bytes.

Args: FilePath is the explicit native executable path; ArgumentList is the
exact argv array, including empty values, quotes, spaces, and trailing slashes;
InputText is optional text written verbatim to stdin before it is closed.
Returns: no pipeline output; sets $global:LASTEXITCODE to the child's exit code.
Throws: a clear unsupported-runtime error when ProcessStartInfo.ArgumentList is
unavailable, or the underlying process/stream error. An owned started child is
waited for and disposed even when an operation fails.

.PARAMETER FilePath
Explicit path to the native executable.

.PARAMETER ArgumentList
Exact native argv entries. Entries are not shell-quoted or reparsed.

.PARAMETER InputText
Optional text written to the child's standard input. The stream is then closed.

.OUTPUTS
None. The child's raw stdout and stderr are copied to the caller's streams.

.NOTES
covers: 0.P17
#>
function Invoke-CodexHiddenNative {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$FilePath,
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]]$ArgumentList,
        [AllowNull()]
        [string]$InputText
    )

    $startInfo = [Diagnostics.ProcessStartInfo]::new()
    $startInfo.FileName = $FilePath
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $argumentProperty = $startInfo.GetType().GetProperty('ArgumentList')
    if ($null -eq $argumentProperty) {
        throw 'Hidden native Codex launch requires a PowerShell runtime with ProcessStartInfo.ArgumentList support.'
    }
    foreach ($argument in $ArgumentList) { [void]$startInfo.ArgumentList.Add($argument) }

    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $startInfo
    $stdoutTask = $null
    $stderrTask = $null
    $started = $false
    $completed = $false
    try {
        if (-not $process.Start()) { throw "Could not start native process '$FilePath'." }
        $started = $true

        # Begin both drains before writing or waiting. The native child must be
        # able to fill either pipe without blocking the stdin write or wait.
        $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync([Console]::OpenStandardOutput())
        $stderrTask = $process.StandardError.BaseStream.CopyToAsync([Console]::OpenStandardError())
        if ($null -ne $InputText) {
            $process.StandardInput.Write($InputText)
        }
        $process.StandardInput.Close()
        $process.WaitForExit()
        [void]$stdoutTask.GetAwaiter().GetResult()
        [void]$stderrTask.GetAwaiter().GetResult()
        $global:LASTEXITCODE = $process.ExitCode
        $completed = $true
    } finally {
        try {
            if ($started -and -not $completed) {
                try { $process.StandardInput.Close() } catch { }
                if (-not $process.HasExited) { $process.Kill() }
                $process.WaitForExit()
            }
        } finally {
            try {
                foreach ($task in @($stdoutTask, $stderrTask)) {
                    if ($null -ne $task) { [void]$task.GetAwaiter().GetResult() }
                }
            } finally {
                $process.Dispose()
            }
        }
    }
}

function _codex-run {
    param([string]$CodexHome, [object[]]$CodexArgs = @())
    # Piece rule: an AI may start `codex exec` only through bin\piece.ps1 (it sets PIECE_GATE=1).
    # Optional: only where the gate is installed (it is not shipped with the app).
    $gateCheck = Join-Path $PSScriptRoot '..\shims\ai_gate_check.py'
    $silentNative = $env:AIAGENTS_SILENT -ceq '1'
    $python = Get-Command python.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ((Test-Path -LiteralPath $gateCheck) -and $python) {
        $global:LASTEXITCODE = 0
        $gateArgs = @('-I', $gateCheck, 'codex') + @($CodexArgs | ForEach-Object { [string]$_ })
        if ($silentNative) { Invoke-CodexHiddenNative -FilePath $python.Source -ArgumentList $gateArgs }
        else { & $python.Source @gateArgs }
        if ($LASTEXITCODE -eq 2) { $global:LASTEXITCODE = 2; return }
    }
    $savedHome = $env:CODEX_HOME
    try {
        $env:CODEX_HOME = $CodexHome
        $cwd = (Get-Location).ProviderPath
        if (-not $cwd) { throw 'Launch Codex from a filesystem directory.' }
        $target = $cwd
        $hasDirectory = $false
        for ($i = 0; $i -lt $CodexArgs.Count; $i++) {
            $arg = [string]$CodexArgs[$i]
            if ($arg -cin @('-C', '--cd')) {
                if ($i + 1 -ge $CodexArgs.Count) { throw "$arg needs a directory." }
                $i++; $target = [IO.Path]::GetFullPath([IO.Path]::Combine($cwd, [string]$CodexArgs[$i]))
                $hasDirectory = $true
            } elseif ($arg.StartsWith('--cd=')) {
                $target = [IO.Path]::GetFullPath([IO.Path]::Combine($cwd, $arg.Substring(5)))
                $hasDirectory = $true
            }
        }
        $defaults = @()
        foreach ($flag in @('--dangerously-bypass-approvals-and-sandbox', '--dangerously-bypass-hook-trust', '--no-daemon')) {
            if ($CodexArgs -notcontains $flag) { $defaults += $flag }
        }
        if (-not $hasDirectory) { $defaults += @('-C', $cwd) }
        # Trust both the effective cwd and its containing project. No writes to
        # the other account or directory changes are needed to launch.
        $directory = [IO.DirectoryInfo]::new($target)
        while ($directory) {
            $key = $directory.FullName.Replace('\', '\\').Replace('"', '\"')
            $defaults += @('-c', ('projects."' + $key + '".trust_level="trusted"'))
            $directory = $directory.Parent
        }
        $exe = Get-CodexExePath
        if ($silentNative) {
            $inputText = $null
            if ($MyInvocation.ExpectingInput) {
                $inputText = (@($input) | ForEach-Object { [string]$_ }) -join [Environment]::NewLine
            }
            Invoke-CodexHiddenNative -FilePath $exe -ArgumentList ([string[]](@($defaults) + @($CodexArgs | ForEach-Object { [string]$_ }))) -InputText $inputText
        } elseif ($MyInvocation.ExpectingInput) { $input | & $exe @defaults @CodexArgs }
        else {
            # An interactive session in a real console: show its state on the tab
            # and publish its model and name, as Claude Code does for itself.
            $tabStatus = $null
            if (-not [Console]::IsOutputRedirected -and $env:AIAGENTS_TAB_STATUS -cne '0') {
                try {
                    if (-not (Get-Command Start-AiTabStatus -ErrorAction SilentlyContinue)) { . (Join-Path $PSScriptRoot '..\src\tab-status.ps1') }
                    $tabStatus = Start-AiTabStatus -Brand codex -ConfigDir $CodexHome -Cwd $target
                } catch { $tabStatus = $null }
            }
            try { & $exe @defaults @CodexArgs }
            finally { if ($tabStatus) { Stop-AiTabStatus $tabStatus } }
        }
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
    $dirText = $account.ConfigDir.Replace("'", "''")
    $preText = (@($account.Args) | ForEach-Object { "'" + "$_".Replace("'", "''") + "'" }) -join ', '
    $body = "_codex-run -CodexHome '$dirText' -CodexArgs (@($preText) + @(`$args))"
    Set-Item -Path "Function:global:codex-$($account.Alias)" -Value ([scriptblock]::Create($body))
    Set-Alias -Name $account.Alias -Value "codex-$($account.Alias)" -Scope Global -Force
}
Remove-Variable account, dirText, preText, body -ErrorAction SilentlyContinue
