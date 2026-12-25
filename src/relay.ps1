# AI PowerShell timestamp relay - a function of the app, no wrapper scripts.
#
# In an interactive AI PowerShell tab, when the user (or an alias/function such as
# an account alias) starts an AI CLI executable, this session-level hook runs
# that executable inside bin\terminal-host.cjs --relay so every message bullet
# gets a first-seen time stamp ("* 01:52:13 message"). Nothing is wrapped or
# replaced at registration time: Enable-AiTimestampRelay only installs a command
# lookup hook, and the decision is made when a CLI is actually invoked.
#
# The hook is a no-op (the CLI runs directly and unchanged) when:
#   - AIAGENTS_NO_TIMESTAMPS=1, or the CLI is already inside a relay
#   - the shell is silent: AIAGENTS_SILENT, workers, AI tool shells, redirected
#     or non-Windows-Terminal consoles (Test-AiSilent), or not an AI PowerShell tab
#   - stdin/stdout is redirected, or the command is in a pipeline / has piped input
#   - the invocation is non-interactive: -p/--print, exec, review, login, mcp,
#     --version/--help, ... (see $script:AiRelayDirectTokens)
#   - the executable, node, or the host's node_modules cannot be found

$script:AiRelayBusy = 0
$script:AiRelayEnabled = $false
$script:AiRelayPrevHook = $null
$script:AiRelayLeafRegex = $null

# Arguments that mean "do not take over the screen": print mode, one-shot or
# administrative subcommands, help and version.
$script:AiRelayDirectFlags = @('-p', '--print', '-h', '--help', '-v', '-V', '--version', '--output-format', '--json')
$script:AiRelayDirectTokens = @(
    'exec', 'e', 'review', 'login', 'logout', 'mcp', 'mcp-server', 'app-server', 'completion', 'apply',
    'doctor', 'update', 'upgrade', 'install', 'setup-token', 'plugin', 'plugins', 'config', 'auth',
    'migrate-installer', 'agents', 'cloud', 'sandbox', 'features', 'help', 'proto', 'debug'
)

function _ai-relay-leaf-regex {
    # Image names of interactive AI CLIs: the brand rules (including user rules),
    # minus ollama (a server) and helper-looking names (hosts, proxies, runners).
    if ($script:AiRelayLeafRegex) { return $script:AiRelayLeafRegex }
    $parts = [Collections.Generic.List[string]]::new()
    foreach ($r in (Get-AiAgentRule)) {
        if ($r.Brand -in 'ai?', 'ollama') { continue }
        $x = "$($r.Exe)"
        if (-not $x -or $x -eq '(?!)') { continue }
        $parts.Add($x.TrimStart('^').TrimEnd('$'))
    }
    if (-not $parts.Count) { return $null }
    $script:AiRelayLeafRegex = [regex]::new('^(?:' + ($parts -join '|') + ')$', 'IgnoreCase')
    return $script:AiRelayLeafRegex
}

function _ai-relay-name-matches {
    param([string]$Name)
    if (-not $Name -or $Name.Length -gt 400) { return $false }
    $leaf = [IO.Path]::GetFileName($Name)
    if (-not $leaf) { return $false }
    if ($leaf.IndexOf('.') -lt 0) { $leaf += '.exe' }
    elseif (-not $leaf.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if ($leaf -match '-(host|proxy|exec|server|runner|setup)') { return $false }
    $rx = _ai-relay-leaf-regex
    return [bool]($rx -and $rx.IsMatch($leaf))
}

function _ai-relay-decision {
    # Pure decision: relay this invocation or run it directly? Environment is read
    # from $env; everything about the console and pipeline is passed in.
    [CmdletBinding()]
    param(
        [object[]]$Arguments = @(),
        [bool]$Silent,
        [bool]$InPipeline,
        [bool]$ExpectingInput,
        [bool]$OutputRedirected,
        [bool]$InputRedirected
    )
    $direct = { param($why) [pscustomobject]@{ Relay = $false; Reason = $why } }
    if ($env:AIAGENTS_NO_TIMESTAMPS -eq '1') { return (& $direct 'AIAGENTS_NO_TIMESTAMPS') }
    if ($env:AIAGENTS_RELAY_ACTIVE) { return (& $direct 'already relayed') }
    if ($env:AIAGENTS_SILENT) { return (& $direct 'AIAGENTS_SILENT') }
    if ($Silent) { return (& $direct 'silent context') }
    if ($env:AIAGENTS_TAB -ne '1' -or $env:AIAGENTS_OWNER_PID -ne [string]$PID) { return (& $direct 'not an AI PowerShell tab') }
    if ($OutputRedirected -or $InputRedirected) { return (& $direct 'redirected stdio') }
    if ($InPipeline -or $ExpectingInput) { return (& $direct 'pipeline') }
    foreach ($a in $Arguments) {
        $s = "$a"
        if ($s -cin $script:AiRelayDirectFlags -or $s -cin $script:AiRelayDirectTokens) { return (& $direct "non-interactive argument '$s'") }
        if ($s -like '--output-format=*' -or $s -like '--print=*') { return (& $direct "non-interactive argument '$s'") }
    }
    return [pscustomobject]@{ Relay = $true; Reason = 'interactive' }
}

function _ai-relay-resolve-exe {
    param([string]$Name)
    if ($Name -match '[\\/:]') {
        if ((Test-Path -LiteralPath $Name -PathType Leaf) -and $Name.EndsWith('.exe', [StringComparison]::OrdinalIgnoreCase)) {
            return (Resolve-Path -LiteralPath $Name).ProviderPath
        }
        return $null
    }
    $c = Get-Command -Name $Name -CommandType Application -ErrorAction Ignore | Where-Object { $_.Source -like '*.exe' } | Select-Object -First 1
    if ($c) { return $c.Source }
    return $null
}

function _ai-relay-host {
    # node + terminal-host.cjs + its dependencies, or $null (then run directly).
    $home_ = Split-Path -Parent $PSScriptRoot
    $hostJs = Join-Path $home_ 'bin\terminal-host.cjs'
    if (-not (Test-Path -LiteralPath $hostJs) -or -not (Test-Path -LiteralPath (Join-Path $home_ 'node_modules\node-pty'))) { return $null }
    $node = $env:AIAGENTS_NODE
    if (-not $node -or -not (Test-Path -LiteralPath $node)) {
        $c = Get-Command -Name node.exe -CommandType Application -ErrorAction Ignore | Select-Object -First 1
        $node = if ($c) { $c.Source } else { $null }
    }
    if (-not $node) { return $null }
    return [pscustomobject]@{ Node = $node; Host = $hostJs }
}

function _ai-relay-spec {
    # JSON [exe, arg...] as base64: exact arguments, quotes, spaces, empty strings.
    param([string]$Exe, [object[]]$Arguments)
    $list = [Collections.Generic.List[string]]::new()
    $list.Add($Exe)
    foreach ($a in $Arguments) { $list.Add("$a") }
    return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject @($list) -Compress)))
}

function _ai-relay-run {
    # Runs one CLI invocation: relayed when eligible, otherwise exactly as typed.
    # Deliberately a simple function (no CmdletBinding) so $input carries piped data.
    param([string]$CommandName, [object[]]$Arguments = @(), [bool]$InPipeline)
    $expecting = $MyInvocation.ExpectingInput
    $pipeIn = if ($expecting) { @($input) } else { $null }
    $plan = $null
    try {
        $d = _ai-relay-decision -Arguments $Arguments -InPipeline $InPipeline -ExpectingInput $expecting `
            -Silent ([bool](Test-AiSilent)) -OutputRedirected ([Console]::IsOutputRedirected) -InputRedirected ([Console]::IsInputRedirected)
        if ($d.Relay) {
            $script:AiRelayBusy++
            try { $exe = _ai-relay-resolve-exe $CommandName; $hostInfo = if ($exe) { _ai-relay-host } } finally { $script:AiRelayBusy-- }
            if ($exe -and $hostInfo) { $plan = @{ Exe = $exe; Host = $hostInfo } }
        }
    } catch { $plan = $null }

    $script:AiRelayBusy++
    try {
        if ($plan) {
            $b64 = _ai-relay-spec -Exe $plan.Exe -Arguments $Arguments
            if ($b64.Length -lt 6000) { & $plan.Host.Node $plan.Host.Host --relay-b64 $b64 }
            else {
                $env:AIAGENTS_RELAY_SPEC_B64 = $b64
                try { & $plan.Host.Node $plan.Host.Host --relay-env } finally { Remove-Item Env:\AIAGENTS_RELAY_SPEC_B64 -ErrorAction Ignore }
            }
        }
        elseif ($expecting) { $pipeIn | & $CommandName @Arguments }
        else { & $CommandName @Arguments }
    } finally { $script:AiRelayBusy-- }
}

function _ai-relay-stub-text {
    param([string]$CommandName)
    $q = _ai-sq $CommandName
    return "`$ai_pipe = `$MyInvocation.PipelineLength -gt 1`n" +
        "if (`$MyInvocation.ExpectingInput) { `$input | _ai-relay-run -CommandName $q -Arguments `$args -InPipeline `$ai_pipe }`n" +
        "else { _ai-relay-run -CommandName $q -Arguments `$args -InPipeline `$ai_pipe }"
}

function Enable-AiTimestampRelay {
    <#.SYNOPSIS Route AI CLI launches in this interactive AI PowerShell tab through the timestamp host.
    Installs a command-lookup hook only; nothing is wrapped until a CLI is invoked.#>
    [CmdletBinding()]
    param()
    if ($script:AiRelayEnabled) { return }
    if ($env:AIAGENTS_TAB -ne '1' -or $env:AIAGENTS_OWNER_PID -ne [string]$PID) { return }
    if (Test-AiSilent) { return }
    $script:AiRelayModule = $ExecutionContext.SessionState.Module
    $script:AiRelayPrevHook = $ExecutionContext.InvokeCommand.PreCommandLookupAction
    $ExecutionContext.InvokeCommand.PreCommandLookupAction = {
        param($commandName, $eventArgs)
        # Every command this hook runs would look itself up again: guard first.
        if ($script:AiRelayBusy -gt 0) { return }
        $script:AiRelayBusy++
        try {
            if ($script:AiRelayPrevHook) { try { & $script:AiRelayPrevHook $commandName $eventArgs } catch { } }
            if ($eventArgs.CommandScriptBlock) { return }
            if (-not (_ai-relay-name-matches $commandName)) { return }
            # A user function or alias of that name resolves itself; its own
            # launch of the executable is what gets relayed.
            if ($commandName -notmatch '[\\/:]') {
                $shadow = Get-Command -Name $commandName -CommandType Alias, Function, Filter, Cmdlet -ErrorAction Ignore
                if ($shadow) { return }
            }
            $eventArgs.CommandScriptBlock = $script:AiRelayModule.NewBoundScriptBlock([scriptblock]::Create(
                (_ai-relay-stub-text -CommandName $commandName)))
            $eventArgs.StopSearch = $true
        } catch { } finally { $script:AiRelayBusy-- }
    }
    $script:AiRelayEnabled = $true
}

function Disable-AiTimestampRelay {
    [CmdletBinding()]
    param()
    if (-not $script:AiRelayEnabled) { return }
    $ExecutionContext.InvokeCommand.PreCommandLookupAction = $script:AiRelayPrevHook
    $script:AiRelayPrevHook = $null
    $script:AiRelayEnabled = $false
}
