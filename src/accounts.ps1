# ============================================================================
# AI accounts - which CLI accounts this machine has, from data, never from code
# ============================================================================
# An account is one CLI (claude, codex, gemini, anything) run with its own
# config dir, selected by an environment variable. Sources, first wins per alias:
#
#   1. the AI PowerShell app's settings.json, key "accounts"
#      ($env:AIPWSH_SETTINGS, else %APPDATA%\<app id ending .aipowershell>\settings.json)
#   2. this toolkit's own %LOCALAPPDATA%\AIAgents\accounts.json
#      ($env:AIAGENTS_ACCOUNTS overrides the path), same shape
#   3. discovery: ~/.claude and ~/.codex when present and not already covered
#
# Each entry: { alias, name, command, envVar, configDir, args } plus optional
#   id     the account tag usage files and rows use (default: alias)
#   label  how the usage box names it (default: "alias (name)", or the provider)
#   match  strings that identify it: an email containing one, or a status-line
#          tag equal to one, belongs to this account
#   pools  model pools to keep visible as "not reported" when absent
#   workerModel  default model when bin\piece.ps1 hands this account a piece
#   fallback     what piece.ps1 suggests when this account's quota is used up
#   unsafe       true = launchers add the CLI's own approval/sandbox bypass flags
#                (codex: --dangerously-bypass-approvals-and-sandbox). Default false.
# configDir may contain %VARS% and a leading ~.
#
# Dot-sourced by the module, the Claude status line and bin\codex-launch.ps1,
# so it must stay standalone and Windows PowerShell 5.1 compatible.
# ============================================================================

# Strips terminal control characters from text that came from files, process
# command lines or providers before it reaches the terminal, so a name cannot
# inject escape sequences. -KeepLayout keeps tab and newline.
function _ai-clean {
    param([AllowNull()][object]$Text, [switch]$KeepLayout)
    if ($null -eq $Text) { return '' }
    if ($KeepLayout) { return ("$Text" -replace '[\x00-\x08\x0b-\x1f\x7f-\x9f]', '') }
    return ("$Text" -replace '[\x00-\x1f\x7f-\x9f]', '')
}

function _ai-acct-expand {
    param([string]$Path)
    if (-not $Path) { return '' }
    $p = [Environment]::ExpandEnvironmentVariables($Path)
    if ($p -match '^~([\\/]|$)') { $p = $env:USERPROFILE + $p.Substring(1) }
    return $p
}

# Comparable form of a directory: full path, no trailing separator, lower case.
function _ai-acct-dirkey {
    param([string]$Path)
    if (-not $Path) { return '' }
    try { $p = [IO.Path]::GetFullPath((_ai-acct-expand $Path)) } catch { $p = _ai-acct-expand $Path }
    return $p.TrimEnd('\', '/').ToLowerInvariant()
}

function Get-AiAccountSource {
    <#.SYNOPSIS The account files in precedence order (app settings, then local).#>
    [CmdletBinding()] param()
    $app = $env:AIPWSH_SETTINGS
    if (-not $app -and $env:APPDATA -and (Test-Path -LiteralPath $env:APPDATA)) {
        $hit = Get-ChildItem -LiteralPath $env:APPDATA -Directory -Filter '*.aipowershell' -ErrorAction SilentlyContinue |
               ForEach-Object { Join-Path $_.FullName 'settings.json' } |
               Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
        if ($hit) { $app = $hit }
    }
    $local = $env:AIAGENTS_ACCOUNTS
    if (-not $local) { $local = Join-Path $env:LOCALAPPDATA 'AIAgents\accounts.json' }
    @(
        [pscustomobject]@{ Source = 'app'; Path = $app }
        [pscustomobject]@{ Source = 'local'; Path = $local }
    )
}

function _ai-acct-read {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return @() }
    try { $j = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json } catch { return @() }
    if ($null -eq $j) { return @() }
    if ($j -is [array]) { return @($j) }
    if ($j.PSObject.Properties['accounts']) { return @($j.accounts) }
    # A one-entry bare array arrives unwrapped from ConvertFrom-Json.
    if ($j.PSObject.Properties['alias']) { return @($j) }
    return @()
}

function _ai-acct-new {
    param($Raw, [string]$Source)
    $alias = "$($Raw.alias)".Trim()
    $command = "$($Raw.command)".Trim()
    if (-not $alias -or -not $command) { return $null }
    # The brand is the CLI's own name (a path or .exe/.cmd suffix is dropped).
    $brand = ([IO.Path]::GetFileNameWithoutExtension(($command -split '\s+')[0])).ToLowerInvariant()
    $kind = if ($brand -match 'claude') { 'claude' } elseif ($brand -match 'codex') { 'codex' } else { 'other' }
    $id = if ("$($Raw.id)") { "$($Raw.id)" } else { $alias }
    $provider = if ($id -eq 'default') { $brand } else { "$brand $id" }
    $name = "$($Raw.name)"
    $display = if ("$($Raw.label)") { "$($Raw.label)" }
               elseif ($name -and $name -ne $alias) { "$alias ($name)" }
               else { $provider }
    $envVar = "$($Raw.envVar)"
    if (-not $envVar) { $envVar = switch ($kind) { 'claude' { 'CLAUDE_CONFIG_DIR' } 'codex' { 'CODEX_HOME' } default { '' } } }
    # No configDir means the CLI's own default login: its env var if set in this
    # process, else its default folder. Kept as "implicit" so an explicitly
    # configured account for the same folder wins the de-duplication.
    $dir = _ai-acct-expand "$($Raw.configDir)"
    $implicit = -not $dir
    if ($implicit -and $env:USERPROFILE) {
        $dir = switch ($kind) {
            'claude' { if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' } }
            'codex'  { if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' } }
            default  { '' }
        }
    }
    [pscustomobject]@{
        Alias     = $alias
        Name      = $name
        Command   = $command
        Brand     = $brand
        Kind      = $kind
        EnvVar    = $envVar
        ConfigDir = $dir
        ImplicitDir = [bool]$implicit
        Aliases   = @($alias)
        Args      = @($Raw.args | Where-Object { $null -ne $_ } | ForEach-Object { "$_" })
        Id        = $id
        Provider  = $provider
        Display   = $display
        Match     = @($Raw.match | Where-Object { "$_" } | ForEach-Object { "$_" })
        Pools     = @($Raw.pools | Where-Object { "$_" } | ForEach-Object { "$_" })
        WorkerModel = "$($Raw.workerModel)"
        Fallback  = "$($Raw.fallback)"
        Unsafe    = ($Raw.unsafe -eq $true)
        Source    = $Source
    }
}

function Get-AiAccount {
    <#
    .SYNOPSIS
      Every configured AI account (app settings, then the local accounts.json,
      then discovered defaults). Never throws; an unreadable file is skipped.
    .PARAMETER NoDiscovery
      Only accounts someone configured (launchers use this, so a discovered
      default never shadows the CLI's own command).
    #>
    [CmdletBinding()] param([switch]$NoDiscovery)
    $out = [System.Collections.Generic.List[object]]::new()
    $aliases = @{}
    foreach ($src in (Get-AiAccountSource)) {
        foreach ($raw in (_ai-acct-read $src.Path)) {
            $a = $null
            try { $a = _ai-acct-new -Raw $raw -Source $src.Source } catch { }
            if (-not $a -or $aliases.ContainsKey($a.Alias.ToLowerInvariant())) { continue }
            $aliases[$a.Alias.ToLowerInvariant()] = $true
            $out.Add($a)
        }
    }
    # One account per config folder (expanded, case-insensitive): the first in
    # precedence order survives, except that an implicit default-login entry
    # (no configDir) yields to an explicitly configured one for the same
    # folder. The survivor keeps its own id and label; the other alias is only
    # recorded in Aliases.
    $byDir = @{}
    $keep = [System.Collections.Generic.List[object]]::new()
    foreach ($a in $out) {
        $key = if ($a.ConfigDir) { _ai-acct-dirkey $a.ConfigDir } else { '' }
        if (-not $key) { $keep.Add($a); continue }
        if (-not $byDir.ContainsKey($key)) { $byDir[$key] = $a; $keep.Add($a); continue }
        $first = $byDir[$key]
        if ($first.ImplicitDir -and -not $a.ImplicitDir) {
            $a.Aliases = @($a.Aliases) + @($first.Aliases)
            $keep[$keep.IndexOf($first)] = $a
            $byDir[$key] = $a
        } else { $first.Aliases = @($first.Aliases) + @($a.Aliases) }
    }
    $out = $keep
    if (-not $NoDiscovery -and $env:USERPROFILE) {
        $dirs = @{}
        foreach ($a in $out) { if ($a.ConfigDir) { $dirs[(_ai-acct-dirkey $a.ConfigDir)] = $true } }
        foreach ($d in @(
            @{ command = 'claude'; dir = '.claude'; envVar = 'CLAUDE_CONFIG_DIR' }
            @{ command = 'codex'; dir = '.codex'; envVar = 'CODEX_HOME' }
        )) {
            $path = Join-Path $env:USERPROFILE $d.dir
            if (-not (Test-Path -LiteralPath $path) -or $dirs.ContainsKey((_ai-acct-dirkey $path))) { continue }
            if ($aliases.ContainsKey($d.command)) { continue }
            $a = _ai-acct-new -Source 'discovered' -Raw ([pscustomobject]@{
                alias = $d.command; command = $d.command; envVar = $d.envVar
                configDir = ('%USERPROFILE%\' + $d.dir); id = 'default'; label = $d.command })
            if ($a) { $out.Add($a) }
        }
    }
    $out.ToArray()
}

# Which claude-type account a status-line tag / email belongs to. Returns the
# account's id, or the tag itself when nothing matches. 'default' (or no tag)
# means the CLI's default config dir.
function Resolve-AiClaudeAccount {
    [CmdletBinding()] param([string]$Tag, [string]$Email, [object[]]$Accounts)
    if (-not $PSBoundParameters.ContainsKey('Accounts')) { $Accounts = Get-AiAccount }
    $claude = @($Accounts | Where-Object { $_.Kind -eq 'claude' })
    foreach ($a in $claude) { if ($Tag -and $a.Id -eq $Tag) { return $a.Id } }
    if ($Email) {
        foreach ($a in $claude) {
            foreach ($m in $a.Match) { if ($Email.IndexOf($m, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $a.Id } }
        }
    }
    foreach ($a in $claude) { foreach ($m in $a.Match) { if ($Tag -and $m -eq $Tag) { return $a.Id } } }
    if (-not $Tag -or $Tag -eq 'default') {
        $def = _ai-acct-dirkey (Join-Path $env:USERPROFILE '.claude')
        $hit = $claude | Where-Object { (_ai-acct-dirkey $_.ConfigDir) -eq $def } | Select-Object -First 1
        if ($hit) { return $hit.Id }
        return 'default'
    }
    return $Tag
}

# The claude-type account whose config dir this is, or $null.
function Get-AiAccountByConfigDir {
    [CmdletBinding()] param([string]$ConfigDir, [string]$Kind, [object[]]$Accounts)
    if (-not $PSBoundParameters.ContainsKey('Accounts')) { $Accounts = Get-AiAccount }
    $key = _ai-acct-dirkey $ConfigDir
    if (-not $key) { return $null }
    $Accounts | Where-Object { (-not $Kind -or $_.Kind -eq $Kind) -and $_.ConfigDir -and (_ai-acct-dirkey $_.ConfigDir) -eq $key } | Select-Object -First 1
}

# How the usage box names a provider ("claude <id>", "codex <id>", ...).
function Get-AiAccountDisplay {
    [CmdletBinding()] param([string]$Provider, [object[]]$Accounts)
    if (-not $PSBoundParameters.ContainsKey('Accounts')) { $Accounts = Get-AiAccount }
    $hit = $Accounts | Where-Object { $_.Provider -eq $Provider } | Select-Object -First 1
    if ($hit) { return $hit.Display }
    return $Provider
}
