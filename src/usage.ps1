#requires -Version 7.0
# ============================================================================
# AI usage / quota
# ============================================================================
# Every provider meters differently, so this normalises whatever each one will
# tell us locally into one shape: pool, percent used, window, reset time.
#
#   codex   `codex app-server` speaks JSON-RPC on stdio. account/rateLimits/read
#           returns every limit pool the account has, including premium ones
#           (e.g. limitId base_model_inference, limitName "gpt-reserve"), plus
#           any rate-limit reset credits. Queried per CODEX_HOME, so every
#           codex-type account (src\accounts.ps1) reports separately.
#   claude  Claude Code hands its status line exact rate_limits on stdin
#           (five_hour, seven_day, spend_limit). The status line script writes
#           them here, so the shell panel can show them without asking
#           Anthropic anything.
#
# Probing codex costs a few seconds, so results are cached and refreshed on a
# timer. Nothing here ever blocks a render: callers read the cache, and kick a
# refresh off asynchronously when it goes stale.
# ============================================================================

. (Join-Path $PSScriptRoot 'usage-opencode.ps1')

$script:AiUsageFile = Join-Path $env:LOCALAPPDATA 'AIAgents\usage.json'
# Only the codex rows are subject to this TTL: each refresh starts one
# app-server per account, and each of those calls chatgpt.com
# (backend-api/wham/usage, plus its model list) - a remote, rate-limited source,
# so it is probed at most once a minute machine-wide. Claude rows are local
# files the status line rewrites on every render; Get-AiUsage reads them fresh
# on every call.
$script:AiUsageTtlSec = 60
# A failed codex probe (network down, chatgpt.com unreachable) keeps the
# account's last good numbers, with their real age, for at most this long.
$script:AiUsageKeepSec = 6 * 3600
$script:AiUsageAsync = $null

function _ai-claude-label-map {
    $raw = Get-AiSetting -Name 'claudeAccountLabels' -Default $null
    $map = @{}
    if ($raw -is [System.Collections.IDictionary]) {
        foreach ($k in $raw.Keys) { $map["$k"] = "$($raw[$k])" }
    } elseif ($raw -is [psobject] -and $raw -isnot [string] -and $raw -isnot [System.ValueType]) {
        foreach ($p in $raw.PSObject.Properties) { $map[$p.Name] = "$($p.Value)" }
    }
    return $map
}

function _ai-claude-display-label {
    param([string]$Label)
    $map = _ai-claude-label-map
    if ($Label -match '^claude\s+(.+)$' -and $map.ContainsKey($Matches[1])) {
        return "claude $($map[$Matches[1]])"
    }
    return $Label
}

# Subscriptions the user always wants visible, even when no session is open and
# there is no fresh data - so an idle account still shows as a line. Seeded with
# the configured accounts (Get-AiAccount); any new account seen in the data is
# added on the fly.
$script:AiSubsFile = Join-Path $env:LOCALAPPDATA 'AIAgents\subscriptions.json'
function _ai-subs-seed { @((Get-AiAccount) | ForEach-Object { $_.Provider }) }
# A claude/codex subscription line exists only while its account is configured in
# accounts.json. A retired account must not come back from a
# leftover subscriptions.json entry or an old usage-claude-<acct>.json cache.
function _ai-subs-allowed([string]$Provider, [string[]]$Seed) {
    if (-not $Provider) { return $false }
    if ($Seed -contains $Provider) { return $true }
    return ($Provider -notmatch '^(claude|codex)\b')
}

function Get-AiSubscriptions {
    <#.SYNOPSIS Every subscription to always show, in a stable order (seed first).#>
    [CmdletBinding()] param()
    $order = [System.Collections.Generic.List[string]]::new()
    foreach ($s in (_ai-subs-seed)) { if (-not $order.Contains($s)) { [void]$order.Add($s) } }
    if (Test-Path -LiteralPath $script:AiSubsFile) {
        $seed = @($order)
        try { foreach ($s in @(Get-Content -LiteralPath $script:AiSubsFile -Raw | ConvertFrom-Json)) { if ((_ai-subs-allowed "$s" $seed) -and -not $order.Contains("$s")) { [void]$order.Add("$s") } } } catch { }
    }
    , $order.ToArray()
}

function Register-AiSubscription {
    <#.SYNOPSIS Persist a newly-seen subscription so it stays visible when idle.#>
    [CmdletBinding()] param([string]$Provider)
    $seed = @(_ai-subs-seed)
    if (-not $Provider -or $seed -contains $Provider -or -not (_ai-subs-allowed $Provider $seed)) { return }
    $cur = @()
    if (Test-Path -LiteralPath $script:AiSubsFile) { try { $cur = @(Get-Content -LiteralPath $script:AiSubsFile -Raw | ConvertFrom-Json) } catch { } }
    if ($cur -notcontains $Provider) {
        $cur += $Provider
        try { $cur | ConvertTo-Json | Set-Content -LiteralPath $script:AiSubsFile -Encoding utf8 } catch { }
    }
}

function _ai-pctcol { param($Pct) if ($null -eq $Pct) { 'DarkGray' } elseif ($Pct -ge 95) { 'Red' } elseif ($Pct -ge 75) { 'Yellow' } else { 'Green' } }

# The `codex` command on PATH is usually an npm .ps1/.cmd shim around node, and
# `codex app-server` needs the real binary on stdio. Resolve the vendored exe
# ourselves rather than depending on anything in the user's profile - this
# module has to work on a machine that has never seen it.
$script:AiCodexExe = $null
function Get-CodexExe {
    [CmdletBinding()]
    param()
    if ($script:AiCodexExe -and (Test-Path -LiteralPath $script:AiCodexExe)) { return $script:AiCodexExe }

    # A profile may already have resolved it; use that if it is there.
    if (Get-Command Get-CodexExePath -ErrorAction SilentlyContinue) {
        $fromProfile = Get-CodexExePath
        if ($fromProfile -and (Test-Path -LiteralPath $fromProfile)) { $script:AiCodexExe = $fromProfile; return $fromProfile }
    }

    # Vendored npm layout: @openai/codex/node_modules/@openai/codex-<plat>/vendor/<triple>/bin/codex.exe
    $pkg = Join-Path $env:APPDATA 'npm\node_modules\@openai\codex\node_modules\@openai'
    if (Test-Path -LiteralPath $pkg) {
        $hit = Get-ChildItem -LiteralPath $pkg -Directory -ErrorAction SilentlyContinue |
               ForEach-Object { Join-Path $_.FullName 'vendor' } |
               Where-Object { Test-Path -LiteralPath $_ } |
               ForEach-Object { Get-ChildItem -LiteralPath $_ -Directory -ErrorAction SilentlyContinue } |
               ForEach-Object { Join-Path $_.FullName 'bin\codex.exe' } |
               Where-Object { Test-Path -LiteralPath $_ } |
               Select-Object -First 1
        if ($hit) { $script:AiCodexExe = $hit; return $hit }
    }

    $cmd = Get-Command codex.exe -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) {
        $script:AiCodexExe = $cmd.Source
        return $script:AiCodexExe
    }
    return $null
}

function _ai-usage-epoch { param([long]$Epoch) if ($Epoch -gt 0) { [DateTimeOffset]::FromUnixTimeSeconds($Epoch).LocalDateTime } else { $null } }

function _ai-window-label {
    param([int]$Minutes)
    if ($Minutes -le 0) { return '' }
    if ($Minutes % 10080 -eq 0) { $w = $Minutes / 10080; return $(if ($w -eq 1) { 'weekly' } else { "${w}wk" }) }
    if ($Minutes % 1440 -eq 0) { $d = $Minutes / 1440; return $(if ($d -eq 1) { 'daily' } else { "${d}d" }) }
    if ($Minutes % 60 -eq 0) { return "$($Minutes / 60)h" }
    return "${Minutes}m"
}

# One private codex app-server on stdio, several JSON-RPC requests, results
# keyed by id. We start our own rather than touching the shared daemon:
# read-only, short-lived, and it cannot disturb a running session.
function _ai-codex-rpc {
    param([string]$CodexHome, [hashtable[]]$Requests, [int]$TimeoutSec = 25)
    $exe = Get-CodexExe
    if (-not $exe) { return @{} }

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $exe
    # A quota reader needs no bundled skills. Avoid reinstalling the shared
    # skills cache while interactive Codex sessions are using it.
    $psi.Arguments = '-c skills.bundled.enabled=false app-server'
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    if ($CodexHome) { $psi.EnvironmentVariables['CODEX_HOME'] = $CodexHome }

    $results = @{}
    $proc = $null
    $stderrTask = $null
    $pages = @{}
    try {
        $proc = [System.Diagnostics.Process]::Start($psi)
        # Drain stderr in the background. codex logs to stderr; with the pipe
        # redirected but never read it fills at 4 KB and the child blocks until
        # our timeout. No ErrorDataReceived handler is attached on purpose: the
        # diagnostic output is saved in finally; a scriptblock callback would
        # run on a thread with no PowerShell runspace.
        $stderrTask = $proc.StandardError.ReadToEndAsync()
        $w = $proc.StandardInput
        $w.WriteLine((@{ jsonrpc = '2.0'; id = 1; method = 'initialize'; params = @{ clientInfo = @{ name = 'aiagents'; title = 'AIAgents'; version = '1.0.0' } } } | ConvertTo-Json -Depth 6 -Compress))
        $w.WriteLine((@{ jsonrpc = '2.0'; method = 'initialized'; params = @{} } | ConvertTo-Json -Compress))
        $want = @{}
        $id = 10
        foreach ($r in $Requests) {
            $id++
            $want[$id] = $r.Key
            $pages[$r.Key] = $r
            $w.WriteLine((@{ jsonrpc = '2.0'; id = $id; method = $r.Method; params = ($r.Params ?? @{}) } | ConvertTo-Json -Depth 6 -Compress))
        }
        $w.Flush()

        $deadline = (Get-Date).AddSeconds($TimeoutSec)
        while ((Get-Date) -lt $deadline -and $want.Count -gt 0) {
            $readTask = $proc.StandardOutput.ReadLineAsync()
            if (-not $readTask.Wait([int]([Math]::Max(500, ($deadline - (Get-Date)).TotalMilliseconds)))) { break }
            $line = $readTask.Result
            if ($null -eq $line) { break }
            if (-not $line.Trim()) { continue }
            try { $m = $line | ConvertFrom-Json } catch { continue }
            if ($null -ne $m.id -and $want.ContainsKey([int]$m.id)) {
                $key = $want[[int]$m.id]
                # A JSON-RPC error (unknown method on this codex version, not
                # logged in, ...) is data, not an exception: the caller notes it.
                if ($null -ne $m.error) { $results["$key.error"] = "$($m.error.message)"; $results[$key] = $null }
                else {
                    $request = $pages[$key]
                    if ($request.Method -eq 'thread/list') {
                        $prior = if ($results.ContainsKey($key)) { @($results[$key].data) } else { @() }
                        $results[$key] = [pscustomobject]@{ data = @($prior) + @($m.result.data); nextCursor = $m.result.nextCursor }
                        if ($m.result.nextCursor) {
                            $request.Params = @{ cursor = $m.result.nextCursor }
                            $id++
                            $want[$id] = $key
                            $w.WriteLine((@{ jsonrpc = '2.0'; id = $id; method = 'thread/list'; params = $request.Params } | ConvertTo-Json -Compress))
                            $w.Flush()
                        }
                    } else { $results[$key] = $m.result }
                }
                $want.Remove([int]$m.id)
                # Timeout measures inactivity, not total pages or total work.
                $deadline = (Get-Date).AddSeconds($TimeoutSec)
            }
        }
        foreach ($pending in @($want.Values)) { $results["$pending.error"] = 'app-server response incomplete (timeout or closed stream)' }
    } catch {
        $results['transport.error'] = $_.Exception.Message
    } finally {
        if ($proc) {
            try {
                $proc.StandardInput.Close()
                if (-not $proc.WaitForExit(1000)) { $proc.Kill($true); $proc.WaitForExit() }
                if ($stderrTask) {
                    $diagnostic = $stderrTask.GetAwaiter().GetResult()
                    if ($diagnostic) {
                        $dir = Join-Path $env:LOCALAPPDATA 'AIAgents'
                        [IO.Directory]::CreateDirectory($dir) | Out-Null
                        Add-Content -LiteralPath (Join-Path $dir 'codex-probe.log') -Value $diagnostic
                    }
                }
            } finally { $proc.Dispose() }
        }
    }
    return $results
}

function Get-CodexUsage {
    [CmdletBinding()]
    param([string]$CodexHome, [string]$Label = 'codex', [int]$TimeoutSec = 25)
    $res = _ai-codex-rpc -CodexHome $CodexHome -TimeoutSec $TimeoutSec -Requests @(
        @{ Key = 'limits'; Method = 'account/rateLimits/read' }
    )
    return @(ConvertFrom-CodexRateLimits -Result $res['limits'] -Label $Label)
}

function ConvertFrom-CodexRateLimits {
    param($Result, [string]$Label)
    $result = $Result
    $rows = @()

    if (-not $result) { return @() }
    # The app-server's JSON-RPC shapes change between codex versions. Take every
    # shape we have seen, skip what we cannot read, and never throw: a pool we do
    # not understand is worth a note in the cache, not a broken usage table.
    try {
        $pools = @()
        if ($result.rateLimitsByLimitId) {
            foreach ($p in $result.rateLimitsByLimitId.PSObject.Properties) { $pools += $p.Value }
        } elseif ($result.rateLimits) {
            $pools += $result.rateLimits
        } elseif ($result.primary -or $result.secondary) {
            $pools += $result                      # oldest shape: one pool at the top level
        }

        foreach ($pool in $pools) {
            if (-not $pool) { continue }
            $poolName = if ($pool.limitName) { "$($pool.limitName)" } elseif ($pool.limitId -eq 'codex' -or -not $pool.limitId) { 'codex' } else { "$($pool.limitId)" }
            foreach ($slot in @('primary', 'secondary')) {
                $win = $pool.$slot
                if (-not $win -or $null -eq $win.usedPercent) { continue }
                $rows += [pscustomobject]@{
                    Provider = $Label
                    Pool     = $poolName
                    Model    = "$($pool.normalModelSlug)"
                    UsedPct  = [double]$win.usedPercent
                    Window   = _ai-window-label ([int]$win.windowDurationMins)
                    ResetsAt = _ai-usage-epoch ([long]$win.resetsAt)
                    Plan     = "$($pool.planType)"
                    Note     = $null
                }
            }
        }
        $credits = $result.rateLimitResetCredits.availableCount
        if ($credits -gt 0 -and $rows) { $rows[0].Note = "$credits reset credit$(if ($credits -ne 1){'s'})" }
    } catch { return @() }
    return $rows
}

# Codex threads: name + cwd + last update, so a running codex can be named by
# the thread it is working (matched on the -C <cwd> from its command line).
$script:AiThreadFile = Join-Path $env:LOCALAPPDATA 'AIAgents\threads.json'

function ConvertFrom-CodexThreads {
    param($Result, [string]$Label)
    $rows = @()
    if (-not $Result -or -not $Result.data) { return $rows }
    foreach ($t in $Result.data) {
        $rows += [pscustomobject]@{
            Provider  = $Label
            Name      = "$($t.name)"
            Cwd       = "$($t.cwd)"
            Model     = "$($t.model)"
            UpdatedAt = [long]$t.updatedAt
            Id        = "$($t.id)"
        }
    }
    return $rows
}

function Get-AiThreadCache {
    <#.SYNOPSIS Cached codex thread list (name, cwd, model, updatedAt) per account.#>
    [CmdletBinding()]
    param()
    if (-not (Test-Path -LiteralPath $script:AiThreadFile)) { return @() }
    try { return @((Get-Content -LiteralPath $script:AiThreadFile -Raw | ConvertFrom-Json).Rows) } catch { return @() }
}

# Claude Code's own numbers, dropped here by the status line script.
function Get-ClaudeUsage {
    [CmdletBinding()]
    param()
    # One file per account the status line has seen (usage-claude-<account>.json).
    # An account only reports while one of its sessions is open; a stale file
    # is still shown, with its age, rather than silently dropped.
    $dir = Join-Path $env:LOCALAPPDATA 'AIAgents'
    $files = @(Get-ChildItem -LiteralPath $dir -Filter 'usage-claude-*.json' -ErrorAction SilentlyContinue)
    $legacy = Join-Path $dir 'usage-claude.json'
    if (-not $files -and (Test-Path -LiteralPath $legacy)) { $files = @(Get-Item -LiteralPath $legacy) }
    $rows = @()
    $map = @{ five_hour = 'session'; seven_day = 'weekly'; spend_limit = 'spend' }

    # One Anthropic account can be reached from more than one config dir,
    # leaving two files for the same quota under different tags. Canonicalise
    # each tag to its configured account (by id, email or a "match" entry in the
    # account data), then keep only the freshest file per real account.
    $accounts = @(Get-AiAccount)
    $loaded = @()
    foreach ($f in $files) {
        try { $d = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        $acct = if ($d.account) { "$($d.account)" } elseif ($f.BaseName -match '^usage-claude-(.+)$') { $Matches[1] } else { '' }
        $email = "$($d.email)"
        $acct = Resolve-AiClaudeAccount -Tag $acct -Email $email -Accounts $accounts
        # Key by the canonical tag so the same account written under different
        # tags collapses to one row, freshest kept.
        $at = [datetime]::MinValue; try { $at = [datetime]$d.At } catch { }
        $loaded += [pscustomobject]@{ D = $d; Acct = $acct; Key = $acct; At = $at }
    }
    $winners = $loaded | Group-Object Key | ForEach-Object {
        $_.Group | Sort-Object At -Descending | Select-Object -First 1
    }

    foreach ($w in $winners) {
        $d = $w.D
        $acct = $w.Acct
        $known = $accounts | Where-Object { $_.Kind -eq 'claude' -and $_.Id -eq $acct } | Select-Object -First 1
        # A cache left by a removed account is not shown (retired accounts stay gone).
        if (-not $known -and $acct -and $acct -ne 'default') { continue }
        $label = if ($known) { _ai-claude-display-label $known.Provider } elseif ($acct -and $acct -ne 'default') { _ai-claude-display-label "claude $acct" } else { 'claude' }
        # Surface EVERY pool Claude reports, not just the three we knew about:
        # five_hour/seven_day are the account's own session/weekly; anything else
        # (spend_limit, or a per-model pool such as fable) becomes its own pool,
        # shown under this account. So a model with its own quota appears the
        # moment Claude Code reports it, no code change needed.
        foreach ($p in $d.rate_limits.PSObject.Properties) {
            $k = $p.Name; $win = $p.Value
            if (-not $win -or $null -eq $win.used_percentage) { continue }
            $window = switch ($k) { 'five_hour' { 'session' } 'seven_day' { 'weekly' } default { '' } }
            $pool = switch ($k) { 'five_hour' { 'claude' } 'seven_day' { 'claude' } 'spend_limit' { 'spend' } default { $k } }
            $rows += [pscustomobject]@{
                Provider = $label
                Pool     = $pool
                Model    = "$($d.model)"
                UsedPct  = [double]$win.used_percentage
                Window   = $window
                ResetsAt = if ($win.resets_at) { _ai-usage-epoch ([long]$win.resets_at) } else { $null }
                Plan     = $null
                Note     = $null
                SeenAt   = $d.At
                Email    = "$($d.email)"
            }
        }
    }
    return $rows
}

# A refresh costs two codex probes (several seconds each). N panels seeing the
# same stale usage.json at once must not all start one, so a refresh announces
# itself in a lock file that other PROCESSES check; a lock older than 60 s is a
# crashed probe and is ignored.
$script:AiUsageLock = Join-Path $env:LOCALAPPDATA 'AIAgents\usage.refreshing'
$script:AiUsageLockSec = 60

function _ai-usage-lock-busy {
    # $true while another refresh holds a fresh lock
    try {
        if (-not (Test-Path -LiteralPath $script:AiUsageLock)) { return $false }
        return (((Get-Date) - (Get-Item -LiteralPath $script:AiUsageLock).LastWriteTime).TotalSeconds -lt $script:AiUsageLockSec)
    } catch { return $false }
}
function _ai-usage-lock-try {
    # Atomic claim (CreateNew), taking over a stale lock. $true when we hold it.
    $dir = Split-Path -Parent $script:AiUsageLock
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    try {
        if ((Test-Path -LiteralPath $script:AiUsageLock) -and -not (_ai-usage-lock-busy)) { [IO.File]::Delete($script:AiUsageLock) }
        $fs = [IO.File]::Open($script:AiUsageLock, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $b = [Text.Encoding]::ASCII.GetBytes("$PID $((Get-Date).ToString('o'))"); $fs.Write($b, 0, $b.Length) } finally { $fs.Dispose() }
        return $true
    } catch { return $false }
}
function _ai-usage-lock-release {
    try { if (Test-Path -LiteralPath $script:AiUsageLock) { [IO.File]::Delete($script:AiUsageLock) } } catch { }
}

function Update-AiUsageCache {
    <#.SYNOPSIS Probe every provider we can read locally and cache the result.#>
    [CmdletBinding()]
    param()
    $rows = @()
    $notes = [System.Collections.Generic.List[string]]::new()
    # The named mutex is held by this refresh runspace for the entire probe.
    # A stale lock file can no longer cause simultaneous app-server fleets.
    $probeMutex = [Threading.Mutex]::new($false, 'Local\AIAgentsUsageRefresh')
    $probeOwned = $false
    try { $probeOwned = $probeMutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $probeOwned = $true }
    if (-not $probeOwned) { $probeMutex.Dispose(); return @(Get-AiUsage) }
    # Announce the probe to other processes (a caller that already holds the
    # lock just re-stamps it). Released in finally, whatever the probes do.
    try { Set-Content -LiteralPath $script:AiUsageLock -Value "$PID $((Get-Date).ToString('o'))" -Encoding ascii -ErrorAction SilentlyContinue } catch { }
    try {
        $rows += Get-ClaudeUsage

        # Each codex-type account has its own home, so each reports separately.
        $homes = @(Get-AiAccount | Where-Object { $_.Kind -eq 'codex' -and $_.ConfigDir } |
                   ForEach-Object { @{ Home = $_.ConfigDir; Label = $_.Provider } })
        $threads = @()
        $prior = @()
        try { if (Test-Path -LiteralPath $script:AiUsageFile) { $prior = @((Get-Content -LiteralPath $script:AiUsageFile -Raw | ConvertFrom-Json).Rows) } } catch { }
        foreach ($h in $homes) {
            if (-not (Test-Path -LiteralPath (Join-Path $h.Home 'auth.json'))) { $notes.Add("$($h.Label): not logged in (no auth.json in its config dir)"); continue }
            $res = _ai-codex-rpc -CodexHome $h.Home -Requests @(
                @{ Key = 'limits';  Method = 'account/rateLimits/read' }
                @{ Key = 'threads'; Method = 'thread/list'; Params = @{} }
            )
            # Version-dependent JSON-RPC: fail soft. No reply, an error reply, or a
            # shape we cannot read each become one line in the cache, never an error.
            $lim = @(ConvertFrom-CodexRateLimits -Result $res['limits'] -Label $h.Label)
            if (-not $lim) {
                if ($res.ContainsKey('limits.error')) { $notes.Add("$($h.Label): app-server error: $($res['limits.error'])") }
                elseif (-not $res.ContainsKey('limits') -or $null -eq $res['limits']) { $notes.Add("$($h.Label): no rate-limit reply from codex app-server (timeout, not logged in, or not installed)") }
                else { $notes.Add("$($h.Label): rate-limit reply in a shape this version does not read (codex updated?)") }
                # Keep the last good numbers (with their own SeenAt, so their age
                # shows) rather than blanking the account on one failed probe.
                $keep = @($prior | Where-Object {
                    $_ -and "$($_.Provider)" -eq $h.Label -and $_.SeenAt -and
                    (((Get-Date) - [datetime]$_.SeenAt).TotalSeconds -lt $script:AiUsageKeepSec) })
                if ($keep) {
                    $lim = $keep
                    $notes.Add("$($h.Label): showing last good data from $(([datetime]$keep[0].SeenAt).ToString('HH:mm'))")
                }
            } else {
                foreach ($r in $lim) { $r | Add-Member -NotePropertyName SeenAt -NotePropertyValue ((Get-Date).ToString('o')) -Force }
            }
            $rows    += $lim
            $threads += @(ConvertFrom-CodexThreads -Result $res['threads'] -Label $h.Label)
            if ($res.ContainsKey('threads.error')) { $notes.Add("$($h.Label): thread/list: $($res['threads.error'])") }
        }
        if (Get-Command Get-AiOpenCodeUsage -ErrorAction SilentlyContinue) {
            try { $rows += @(Get-AiOpenCodeUsage) } catch { }
        }
        try {
            $tp = "$($script:AiThreadFile).$PID.tmp"
            ([pscustomobject]@{ At = (Get-Date).ToString('o'); Rows = $threads }) | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tp -Encoding utf8
            Move-Item -LiteralPath $tp -Destination $script:AiThreadFile -Force
        } catch { }

        $dir = Split-Path -Parent $script:AiUsageFile
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $payload = [pscustomobject]@{ At = (Get-Date).ToString('o'); Rows = $rows; Notes = @($notes) }
        try {
            $tmp = "$($script:AiUsageFile).$PID.tmp"
            $payload | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $tmp -Encoding utf8
            Move-Item -LiteralPath $tmp -Destination $script:AiUsageFile -Force
        } catch { }
    } finally {
        _ai-usage-lock-release
        if ($probeOwned) { $probeMutex.ReleaseMutex() }
        $probeMutex.Dispose()
    }
    return $rows
}

function Update-AiUsageIfStale {
    <#
    .SYNOPSIS
      Refresh the usage cache only if it is older than MaxAgeSec. Lets a worker
      that already runs (the status line's agent-snapshot refresher) keep codex
      quota fresh too, without probing codex on every pass. Claude quota does not
      need this - the status line writes it from stdin on every render.
    #>
    [CmdletBinding()] param([int]$MaxAgeSec = 120)
    $stale = $true
    if (Test-Path -LiteralPath $script:AiUsageFile) {
        try { $stale = (((Get-Date) - (Get-Item -LiteralPath $script:AiUsageFile).LastWriteTime).TotalSeconds -gt $MaxAgeSec) } catch { }
    }
    if ($stale) { Update-AiUsageCache | Out-Null }
}

function Get-AiUsage {
    <#
    .SYNOPSIS
      Cached usage for every provider that will tell us locally.
    .PARAMETER Refresh
      Probe now instead of reading the cache (takes a few seconds).
    .PARAMETER Async
      Kick off a background refresh when the cache is stale, and return whatever
      the cache has right now. Used by the live panel so a render never blocks.
    .PARAMETER TtlSec
      A positive value overrides the cache TTL in seconds; zero or a negative
      value uses the default.
    #>
    [CmdletBinding()]
    param([switch]$Refresh, [switch]$Async, [int]$TtlSec = 0)

    if ($TtlSec -le 0) { $TtlSec = $script:AiUsageTtlSec }
    if ($Refresh) { return Update-AiUsageCache }

    # Reap a finished background refresh on EVERY call (not only when stale), so
    # the runspace is EndInvoke'd and disposed as soon as we notice, instead of
    # being retained for the life of the panel.
    if ($script:AiUsageAsync -and $script:AiUsageAsync.Handle.IsCompleted) {
        try { $script:AiUsageAsync.Shell.EndInvoke($script:AiUsageAsync.Handle) } catch { }
        try { $script:AiUsageAsync.Shell.Dispose() } catch { }
        $script:AiUsageAsync = $null
    }

    $rows = @(); $age = [double]::PositiveInfinity
    if (Test-Path -LiteralPath $script:AiUsageFile) {
        try {
            $d = Get-Content -LiteralPath $script:AiUsageFile -Raw | ConvertFrom-Json
            $rows = @($d.Rows)
            $age = ((Get-Date) - [datetime]$d.At).TotalSeconds
        } catch { }
    }

    # At most one refresh per process (AiUsageAsync) AND per machine (the lock
    # file): N panels that all see the same stale file elect one prober.
    if ($Async -and $age -gt $TtlSec -and -not $script:AiUsageAsync -and (_ai-usage-lock-try)) {
        # The runspace imports the manifest once (no dot-sourcing of src files,
        # which re-ran their import-time work) and releases the lock when done.
        $manifest = Join-Path (Split-Path -Parent $PSScriptRoot) 'AIAgents.psd1'
        $ps = [powershell]::Create()
        [void]$ps.AddScript({
            param($manifest, $lock)
            $global:AiStatusWorker = $true
            try {
                Import-Module $manifest -DisableNameChecking -ErrorAction Stop
                Update-AiUsageCache | Out-Null
            } finally {
                try { if (Test-Path -LiteralPath $lock) { [IO.File]::Delete($lock) } } catch { }
            }
        }).AddArgument($manifest).AddArgument($script:AiUsageLock)
        $script:AiUsageAsync = @{ Shell = $ps; Handle = $ps.BeginInvoke() }
    }

    # Claude rows come straight from the status line's files (cheap, local), so
    # they are as fresh as the last render rather than as old as the codex probe.
    $claude = @(Get-ClaudeUsage)
    $rows = @($rows | Where-Object { $_ -and "$($_.Provider)" -notlike 'claude*' })
    foreach ($r in $rows) {
        # A codex row kept from an earlier probe reports its own age.
        $a = $age
        if ($r.SeenAt) { try { $a = ((Get-Date) - [datetime]$r.SeenAt).TotalSeconds } catch { } }
        $r | Add-Member -NotePropertyName AgeSec -NotePropertyValue ([int][Math]::Min($a, [int]::MaxValue)) -Force
    }
    foreach ($r in $claude) { $r | Add-Member -NotePropertyName AgeSec -NotePropertyValue 0 -Force }
    return @($claude) + @($rows)
}

function Format-AiUsageCell {
    <#.SYNOPSIS One compact right-hand cell, e.g. "codex 72% wk 3d" .#>
    [CmdletBinding()]
    param([object]$Row)
    if (-not $Row) { return '' }
    $pct = [int][Math]::Round($Row.UsedPct)
    $left = ''
    if ($Row.ResetsAt) {
        $d = ([datetime]$Row.ResetsAt) - (Get-Date)
        $left = if ($d.TotalSeconds -le 0) { 'now' }
                elseif ($d.TotalDays -ge 1) { "$([int]$d.TotalDays)d" }
                elseif ($d.TotalHours -ge 1) { "$([int]$d.TotalHours)h" }
                else { "$([int]$d.TotalMinutes)m" }
    }
    return ("{0} {1}% {2} {3}" -f $Row.Pool, $pct, $Row.Window, $left).Trim()
}

# Every consumer (panel, status line, `usage`) draws the same table: provider,
# what is being metered, percent right-aligned, time to reset. One place to
# decide what those columns say.
function Get-AiUsageTable {
    [CmdletBinding()]
    param([switch]$Refresh, [switch]$Async)
    $rows = @(Get-AiUsage -Refresh:$Refresh -Async:$Async)
    foreach ($r in ($rows | Sort-Object Provider, @{e = { $_.Pool -ne $_.Provider.Split(' ')[0] }}, Window)) {
        $brand = "$($r.Provider)".Split(' ')[0]
        # A brand's own pool is described by its window ("session", "weekly");
        # a named pool (gpt-reserve) is described by its name.
        $what = if ($r.Pool -eq $brand -or $r.Pool -eq 'claude' -or $r.Pool -eq 'codex') { $r.Window } else { $r.Pool }
        $left = ''
        if ($r.ResetsAt) {
            $d = ([datetime]$r.ResetsAt) - (Get-Date)
            $left = if ($d.TotalSeconds -le 0) { 'now' }
                    elseif ($d.TotalDays -ge 1) { "$([int]$d.TotalDays)d" }
                    elseif ($d.TotalHours -ge 1) { "$([int]$d.TotalHours)h" }
                    else { "$([int]$d.TotalMinutes)m" }
        }
        [pscustomobject]@{
            Provider = $r.Provider
            What     = $what
            Pct      = [int][Math]::Round($r.UsedPct)
            Left     = $left
            Note     = $r.Note
            AgeSec   = $r.AgeSec
        }
    }
    # Accounts whose CLI has no usage reader: listed, never guessed.
    foreach ($a in @(Get-AiAccount | Where-Object Kind -eq 'other')) {
        [pscustomobject]@{ Provider = $a.Provider; What = ''; Pct = $null; Left = ''; Note = 'no usage reader'; AgeSec = $null }
    }
}

# Time-to-reset in one short token: now / 12m / 3h / 2d.
function _ai-usage-left {
    param($ResetsAt)
    if (-not $ResetsAt) { return '' }
    try { $d = ([datetime]$ResetsAt) - (Get-Date) } catch { return '' }
    if ($d.TotalSeconds -le 0) { return 'now' }
    if ($d.TotalDays -ge 1) { return "$([int]$d.TotalDays)d" }
    if ($d.TotalHours -ge 1) { return "$([int]$d.TotalHours)h" }
    return "$([int]$d.TotalMinutes)m"
}

# Which column a window belongs in: the short rolling window is "session", the
# multi-day one is "weekly". Claude labels them exactly; codex's short window is
# "5h" and its long one "weekly".
function _ai-usage-bucket {
    param([string]$Window)
    if ($Window -match 'week|wk') { return 'weekly' }
    if ($Window -match '^\s*(\d+)d\s*$' -and [int]$Matches[1] -ge 2) { return 'weekly' }
    return 'session'
}

# Pivot the flat rows into one entry per account (session + weekly side by side)
# plus the special/premium pools (gpt-reserve, fable, ...) listed once each.
function Get-AiUsageGrid {
    [CmdletBinding()]
    param([switch]$Refresh, [switch]$Async)
    $rows = @(Get-AiUsage -Refresh:$Refresh -Async:$Async)

    # One entry per subscription, seeded so idle accounts still appear. Each
    # carries its own session + weekly, plus any model-specific pools (fable,
    # gpt-reserve, spend) nested underneath the account they belong to.
    $subs = [ordered]@{}
    foreach ($prov in (Get-AiSubscriptions)) {
        $parts = "$prov" -split '\s+', 2
        $subs[$prov] = [pscustomobject]@{
            Provider = $prov; Brand = $parts[0]; Acct = "$($parts[1])"
            SessionPct = $null; SessionLeft = ''; WeeklyPct = $null; WeeklyLeft = ''
            Pools = [System.Collections.Generic.List[object]]::new(); AgeSec = $null; Active = $false; NoReader = $false; NoData = $false
        }
    }
    # An account whose CLI has no usage reader still gets its line, saying so.
    $accounts = @(Get-AiAccount)
    foreach ($a in $accounts) { if ($a.Kind -eq 'other' -and $subs.Contains($a.Provider)) { $subs[$a.Provider].NoReader = $true } }
    $age = 0
    foreach ($r in $rows) {
        if ($r.AgeSec -gt $age) { $age = [int]$r.AgeSec }
        $prov = "$($r.Provider)"
        if (-not $subs.Contains($prov)) {
            Register-AiSubscription $prov
            $parts = $prov -split '\s+', 2
            $subs[$prov] = [pscustomobject]@{ Provider = $prov; Brand = $parts[0]; Acct = "$($parts[1])"; SessionPct = $null; SessionLeft = ''; WeeklyPct = $null; WeeklyLeft = ''; Pools = [System.Collections.Generic.List[object]]::new(); AgeSec = $null; Active = $false; NoReader = $false; NoData = $false }
        }
        $s = $subs[$prov]
        $s.Active = $true
        if ($null -ne $r.AgeSec) { $s.AgeSec = [int]$r.AgeSec }
        $pct = [int][Math]::Round($r.UsedPct)
        $left = _ai-usage-left $r.ResetsAt
        $isMain = ($r.Pool -eq $s.Brand -or $r.Pool -in 'claude', 'codex')
        if ($isMain -and $r.Window -ne 'spend') {
            if ((_ai-usage-bucket $r.Window) -eq 'weekly') { $s.WeeklyPct = $pct; $s.WeeklyLeft = $left }
            else { $s.SessionPct = $pct; $s.SessionLeft = $left }
        }
        else {
            $name = if ($r.Window -eq 'spend') { 'spend' } else { "$($r.Pool)" }
            if (-not ($s.Pools | Where-Object { $_.Name -eq $name })) {
                $s.Pools.Add([pscustomobject]@{ Name = $name; Pct = $pct; Left = $left; Note = $r.Note })
            }
        }
    }
    # A claude-type account whose status line has never written numbers says so
    # (its quota appears once one of its sessions renders a status line).
    foreach ($a in $accounts) { if ($a.Kind -eq 'claude' -and $subs.Contains($a.Provider) -and -not $subs[$a.Provider].Active) { $subs[$a.Provider].NoData = $true } }
    # Keep the requested premium pools visible when the provider omits them.
    # A dash means the source did not report a value; never turn it into 0%.
    foreach ($spec in @($accounts | ForEach-Object { $a = $_; $a.Pools | ForEach-Object { @{ Provider = $a.Provider; Name = $_ } } })) {
        $s = $subs[$spec.Provider]
        if ($s -and -not @($s.Pools | Where-Object { $_.Name -eq $spec.Name }).Count) {
            $s.Pools.Add([pscustomobject]@{ Name = $spec.Name; Pct = $null; Left = ''; Note = 'not reported' })
        }
    }
    [pscustomobject]@{ Subscriptions = @($subs.Values); AgeSec = $age }
}

function Show-AiUsage {
    <#.SYNOPSIS Print quota: one line per subscription (session + weekly), model pools nested.#>
    [CmdletBinding()]
    param([switch]$Refresh)
    $grid = Get-AiUsageGrid -Refresh:$Refresh
    $accounts = @(Get-AiAccount)
    if (-not $grid.Subscriptions) { Write-Host 'No usage data available.' -ForegroundColor DarkGray; return }
    Write-Host ''
    Write-Host ('  {0,-14}{1,-9}{2}' -f 'usage', 'session', 'weekly') -ForegroundColor DarkGray
    foreach ($s in $grid.Subscriptions) {
        $prov = Get-AiAccountDisplay -Provider $s.Provider -Accounts $accounts
        Write-Host ('  {0,-14}' -f $prov) -ForegroundColor $(if ($s.Active) { 'White' } else { 'DarkGray' }) -NoNewline
        if ($s.NoData) { Write-Host 'no data yet - run it once' -ForegroundColor DarkGray; continue }
        foreach ($pair in @(@{ p = $s.SessionPct; l = $s.SessionLeft }, @{ p = $s.WeeklyPct; l = $s.WeeklyLeft })) {
            if ($null -eq $pair.p) { Write-Host ('{0,4} ' -f '-') -ForegroundColor DarkGray -NoNewline }
            else { Write-Host ('{0,3}%' -f $pair.p) -ForegroundColor (_ai-pctcol $pair.p) -NoNewline }
            Write-Host (' {0,-4}' -f $pair.l) -ForegroundColor DarkGray -NoNewline
        }
        if ($s.NoReader) { Write-Host '  no usage reader' -ForegroundColor DarkGray -NoNewline }
        elseif (-not $s.Active) { Write-Host '  idle' -ForegroundColor DarkGray -NoNewline }
        Write-Host ''
        foreach ($p in $s.Pools) {
            Write-Host ('    {0,-12}' -f $p.Name) -ForegroundColor DarkCyan -NoNewline
            Write-Host $(if ($null -eq $p.Pct) { '   -' } else { ('{0,3}%' -f $p.Pct) }) -ForegroundColor (_ai-pctcol $p.Pct) -NoNewline
            Write-Host ('  {0}' -f $(if ($p.Left) { "($($p.Left))" } else { '' })) -ForegroundColor DarkGray -NoNewline
            if ($p.Note) { Write-Host ("  $($p.Note)") -ForegroundColor DarkGreen -NoNewline }
            Write-Host ''
        }
    }
    # one line per provider the last probe could not read (see Update-AiUsageCache)
    try {
        if (Test-Path -LiteralPath $script:AiUsageFile) {
            foreach ($n in @((Get-Content -LiteralPath $script:AiUsageFile -Raw | ConvertFrom-Json).Notes)) { if ($n) { Write-Host "  $n" -ForegroundColor DarkGray } }
        }
    } catch { }
    Write-Host ''
}

Set-Alias -Name usage -Value Show-AiUsage -Scope Global -Force
