#requires -Version 7.0
# ============================================================================
# AI agent visibility - brand-agnostic, grouped by owning tab
# ============================================================================
# Every AI CLI here can spawn agents of a DIFFERENT brand, and can spawn them
# where no terminal will ever show them. Real shapes seen on this box:
#
#   pwsh tab -> claude -> bash -> codex exec        (cross-brand, this tab)
#   pwsh tab -> codex  -> claude -p                 (cross-brand, this tab)
#   wscript .vbs -> python -> codex exec            (scheduled, no terminal)
#   python worker -> claude -p                      (headless, no terminal)
#
# The view is deliberately NOT a flat list of everything. It is grouped by the
# terminal tab that owns each agent: YOUR tab first with its whole tree, then
# every other tab as its own block, then a block for agents no terminal owns.
#
# Tabs are named. `tabname "Build verification"` sets the Windows Terminal
# tab title AND records it so every other shell, and the Claude Code status
# line, label that group with the same name. Unnamed tabs fall back to their
# shell pid. Renaming a tab through Windows Terminal's own UI cannot be read
# back by any process, so `tabname` is the supported way to name one.
#
# This is a READ path. It never changes how anything is launched - hidden
# launch is deliberate here, and the fix for "I can't see them" is a view.
#
#   agents            your tab's agents first, then every other tab
#   agents -All       include helpers and the shells/tools agents spawned
#   agents -Here      only this tab
#   agents -Detached  only agents no terminal owns
#   agentsw           live view, new agents flagged NEW
#   tabname <name>    name this tab (shows as the group heading everywhere)
#   Get-AiAgent       objects, for piping
#   Stop-AiAgent      guarded kill (never touches this shell's own chain)
#
# New brand? Add a rule below, or drop one into
# %LOCALAPPDATA%\AIAgents\rules.json - picked up on the next call:
#   [{ "Brand":"foo", "Color":"Green", "Exe":"^foo\\.exe$", "Cmd":"foo-cli" }]
# ============================================================================

$script:AiStateDir = Join-Path $env:LOCALAPPDATA 'AIAgents'
$script:AiTabsFile = Join-Path $script:AiStateDir 'tabs.json'
$script:AiLineageFile = Join-Path $script:AiStateDir 'lineage.json'

# Everything under %LOCALAPPDATA%\AIAgents is writable by the (unelevated) user.
# An elevated process must not let those files steer a kill, so kill-relevant
# readers (rules.json, lineage.json) are ignored when this returns $true.
$script:AiElevated = $null
function _ai-is-elevated {
    if ($null -eq $script:AiElevated) {
        $script:AiElevated = $false
        try {
            $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
            $script:AiElevated = ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        } catch { }
    }
    return $script:AiElevated
}

# True only when the process is owned by the current user. Every kill path asks
# this first (scheduler.ps1 too); any failure to read the owner means "no".
function _ai-owner-is-me([int]$Id) { try { $sid = (Get-CimInstance Win32_Process -Filter "ProcessId=$Id" -ErrorAction Stop | Invoke-CimMethod -MethodName GetOwnerSid -ErrorAction Stop).Sid; return $sid -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value } catch { return $false } }

# Built-in brand rules. Exe matches the image name, Cmd matches anywhere in the
# command line (catches `node some\@vendor\cli.js` shapes). Helper marks a
# brand's own internal plumbing so the default view can roll it up.
$script:AiAgentRulesBuiltIn = @(
    @{ Brand = 'claude'; Color = 'Magenta'
       Exe   = '^claude(-code)?\.exe$'
       Cmd   = '@anthropic-ai[\\/]claude-code|claude-code[\\/]bin[\\/]claude|[\\/]claude-code[\\/]cli\.js'
       # Only claude.exe acting as an MCP server (`claude mcp serve`) is
       # plumbing. Matching "mcp" anywhere hid real workers whose prompts or
       # paths merely mentioned it (e.g. worker-mcp-native.py).
       Helper= 'claude(\.exe)?"?\s+mcp\s+serve\b' }

    @{ Brand = 'codex'; Color = 'Cyan'
       Exe   = '^codex(-code-mode-host|-tui|-exec|-responses-api-proxy)?\.exe$'
       Cmd   = '@openai[\\/]codex|[\\/]OpenAI[\\/]Codex[\\/]'
       # Tools Codex ships beside itself (codex-path\rg.exe, codex-resources\*) match
       # the @openai\codex path but are commands a Codex shell ran, not agents. A hung
       # one outlived its session and showed in the footer as a phantom Codex agent.
       Helper= 'node_repl\.exe|runtimes[\\/]cua_node|code-mode-host|\bapp-server\b|^rg\.exe\b|^codex-command-runner\.exe\b|^codex-windows-sandbox-setup\.exe\b' }

    @{ Brand = 'gemini'; Color = 'Blue'
       Exe   = '^gemini(-cli)?\.exe$'
       Cmd   = '@google[\\/]gemini-cli|google-gemini[\\/]' }

    @{ Brand = 'copilot'; Color = 'DarkCyan'
       Exe   = '^(copilot|gh-copilot|copilot-language-server)\.exe$'
       Cmd   = '@github[\\/]copilot|copilot-language-server' }

    @{ Brand = 'cursor'; Color = 'DarkMagenta'
       Exe   = '^cursor-agent\.exe$'
       Cmd   = 'cursor-agent' }

    @{ Brand = 'openclaw'; Color = 'Yellow'
       Exe   = '^openclaw\.exe$'
       Cmd   = 'openclaw' }

    @{ Brand = 'opencode'; Color = 'DarkYellow'
       Exe   = '^opencode\.exe$'
       Cmd   = 'opencode-ai[\\/]|[\\/]opencode[\\/]' }

    @{ Brand = 'aider';  Color = 'Green';       Exe = '^aider\.exe$';  Cmd = '[\\/]aider[\\/]__main__|\baider\b --' }
    @{ Brand = 'goose';  Color = 'DarkGreen';   Exe = '^goose\.exe$';  Cmd = 'block[\\/]goose|goose-cli' }
    @{ Brand = 'amp';    Color = 'DarkBlue';    Exe = '^amp\.exe$';    Cmd = 'sourcegraph[\\/]amp' }
    @{ Brand = 'qwen';   Color = 'DarkRed';     Exe = '^qwen(-code)?\.exe$'; Cmd = '@qwen-code[\\/]|qwen-code' }
    @{ Brand = 'kimi';   Color = 'DarkRed';     Exe = '^kimi\.exe$';   Cmd = 'moonshot|kimi-cli' }
    @{ Brand = 'ollama'; Color = 'Gray';        Exe = '^ollama(_llama_server)?\.exe$'; Cmd = '[\\/]ollama[\\/]'
       Helper= 'ollama_llama_server|\brunner\b' }

    # Last resort: something agentic we have no rule for. Strong markers only,
    # and never a plain shell/interpreter - those are reported as the launcher
    # of a real agent instead of being mistaken for one.
    @{ Brand = 'ai?'; Color = 'Red'
       Exe   = '(?!)'
       Cmd   = '--dangerously-skip-permissions|--dangerously-bypass-approvals|--yolo\b|\bmcp-server\b|api\.anthropic\.com|api\.openai\.com' }
)

$script:AiShellNames = '^(pwsh|powershell|cmd|bash|sh|wsl|ubuntu)\.exe$'
$script:AiCarrierNames = '^(cmd|pwsh|powershell|bash|sh|dash|conhost|openconsole|wscript|cscript|python|python3|py|node|npm|npx|deno|bun|git|env|wsl|ubuntu)\.exe$'
$script:AiSystemPattern = 'mscopilot|Microsoft[\\/]Copilot[\\/]|codex-windows-sandbox-service|WindowsApps.*OpenAI\.Codex.*service'

function Get-AiAgentRule {
    <#.SYNOPSIS Brand rules in effect: built-ins plus %LOCALAPPDATA%\AIAgents\rules.json (user rules win).#>
    [CmdletBinding()]
    param()
    $rules = @()
    $userFile = Join-Path $script:AiStateDir 'rules.json'
    # rules.json is user-writable; a forged rule could classify any process as
    # an agent and so make it a kill target. Elevated: built-ins only.
    if (-not (_ai-is-elevated) -and (Test-Path -LiteralPath $userFile)) {
        try {
            foreach ($r in (Get-Content -LiteralPath $userFile -Raw | ConvertFrom-Json)) {
                $rules += @{
                    Brand  = "$($r.Brand)"
                    Color  = if ($r.Color) { "$($r.Color)" } else { 'White' }
                    Exe    = if ($r.Exe)    { "$($r.Exe)" }    else { '(?!)' }
                    Cmd    = if ($r.Cmd)    { "$($r.Cmd)" }    else { '(?!)' }
                    Helper = if ($r.Helper) { "$($r.Helper)" } else { $null }
                }
            }
        } catch { Write-Warning "AIAgents: ignoring $userFile - $($_.Exception.Message)" }
    }
    $builtin  = $script:AiAgentRulesBuiltIn | Where-Object { $_.Brand -ne 'ai?' }
    $fallback = $script:AiAgentRulesBuiltIn | Where-Object { $_.Brand -eq 'ai?' }
    return @($rules) + @($builtin) + @($fallback)
}

# Rules and the combined prefilter regex, rebuilt only when rules.json changes.
$script:AiRulesCache = $null
$script:AiRulePrefilter = $null
$script:AiRulesStamp = ''
function _ai-rules-cached {
    $userFile = Join-Path $script:AiStateDir 'rules.json'
    $stamp = if (Test-Path -LiteralPath $userFile) { "$((Get-Item -LiteralPath $userFile).LastWriteTimeUtc.Ticks)" } else { 'none' }
    if ($script:AiRulesCache -and $script:AiRulesStamp -eq $stamp) { return $script:AiRulesCache }
    $rules = @(Get-AiAgentRule)
    $script:AiRulesCache = $rules
    $script:AiRulePrefilter = '(' + (($rules | ForEach-Object { $_.Exe; $_.Cmd }) -join '|') + ')'
    $script:AiRulesStamp = $stamp
    return $rules
}

# ---------------------------------------------------------------------------
# Shared snapshot
# ---------------------------------------------------------------------------
# Get-AiAgent writes what it found to agents.json (throttled), and consumers
# that only need a recent picture (panels, the Claude status line, an AI's
# `aiagents agents -json`) read it with Get-AiAgent -Cached. One process does
# the fleet-wide work; everybody else reads a file.

$script:AiSnapshotFile = Join-Path $script:AiStateDir 'agents.json'
$script:AiSnapshotWroteAt = [datetime]::MinValue

function _ai-mask-secrets {
    param([string]$Text)
    if ($null -eq $Text) { return $null }
    $masked = $Text -replace '(?i)((?:api[_-]?key|token|secret|password|passwd|bearer)\s*[=:\s]\s*)[^\s&]+', '$1***'
    $masked = $masked -replace '(?i)([?&](?:key|token|sig|secret|password|access_token)=)[^&#\s]*', '$1***'
    $masked = $masked -replace '(?i)(x-api-key\s*:\s*)[^\s,;]+', '$1***'
    $masked = $masked -replace '(?i)(sk-ant-|github_pat_|sk-|ghp_|gho_|xoxb-|xoxp-|AKIA|AIza)[A-Za-z0-9_-]{8,}', '$1***'
    return $masked
}

function _ai-snapshot-write {
    param([object[]]$Rows)
    if (((Get-Date) - $script:AiSnapshotWroteAt).TotalSeconds -lt 10) { return }
    $script:AiSnapshotWroteAt = Get-Date
    try {
        [void](_ai-state-dir)
        $slim = foreach ($r in $Rows) {
            $o = [ordered]@{}
            foreach ($p in $r.PSObject.Properties) {
                $v = $p.Value
                switch ($p.Name) {
                    'CommandLine' {
                        $v = if ($v -and $v.Length -gt 200) { $v.Substring(0, 200) } else { $v }
                        # agents.json is readable by every consumer: mask secret-looking values.
                        if ($v) { $v = _ai-mask-secrets $v }
                    }
                    'Age'         { $v = [long]$r.Age.Ticks }
                    'Started'     { $v = if ($r.Started) { $r.Started.ToString('o') } else { $null } }
                }
                $o[$p.Name] = $v
            }
            $o
        }
        $doc = @{ at = (Get-Date).ToString('o'); naming_schema = 2; agents = @($slim) }
        $tmp = "$($script:AiSnapshotFile).$PID.tmp"
        ($doc | ConvertTo-Json -Depth 6 -Compress) | Set-Content -LiteralPath $tmp -Encoding utf8 -ErrorAction Stop -WhatIf:$false -Confirm:$false
        $done = $false
        for ($try = 0; $try -lt 8 -and -not $done; $try++) {
            try { [System.IO.File]::Move($tmp, $script:AiSnapshotFile, $true); $done = $true } catch { Start-Sleep -Milliseconds 25 }
        }
        if (-not $done) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    } catch { }
}

function _ai-snapshot-read {
    param([int]$MaxAgeSec = 30)
    if (-not (Test-Path -LiteralPath $script:AiSnapshotFile)) { return $null }
    try {
        $f = Get-Item -LiteralPath $script:AiSnapshotFile
        if (((Get-Date) - $f.LastWriteTime).TotalSeconds -gt $MaxAgeSec) { return $null }
        $doc = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json
        if ($doc.naming_schema -ne 2) { return $null }
        $now = Get-Date
        $rows = foreach ($a in @($doc.agents)) {
            $started = if ($a.Started) { [datetime]$a.Started } else { $null }
            $a.Started = $started
            $a.Age = if ($started) { $now - $started } else { [TimeSpan]::Zero }
            $a.PSObject.TypeNames.Insert(0, 'Ai.Agent')
            $a
        }
        return @($rows)
    } catch { return $null }
}

function Get-AiAgentSnapshot {
    <#.SYNOPSIS When the shared agents.json snapshot was written and how many rows it holds.#>
    [CmdletBinding()] param()
    if (-not (Test-Path -LiteralPath $script:AiSnapshotFile)) { return $null }
    $f = Get-Item -LiteralPath $script:AiSnapshotFile
    $n = 0; try { $n = @((Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json).agents).Count } catch { }
    [pscustomobject]@{ Path = $f.FullName; At = $f.LastWriteTime; AgeSec = [int]((Get-Date) - $f.LastWriteTime).TotalSeconds; Agents = $n }
}

# The Claude status line writes one sidecar per session (models\claude-<pid>.json:
# model + session_name). Read the directory once per Get-AiAgent instead of
# once per agent, once per tab and once for the name check (21 reads for 8 agents).
$script:AiSidecars = $null
function _ai-sidecars-load {
    $h = @{}
    foreach ($f in (Get-ChildItem -LiteralPath $script:AiModelDir -Filter '*.json' -ErrorAction SilentlyContinue)) {
        try { $h[$f.BaseName] = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { }
    }
    $script:AiSidecars = $h
    return $h
}

# ---------------------------------------------------------------------------
# Tab identity
# ---------------------------------------------------------------------------
# A "tab" is the outermost shell process under a terminal host. Its name comes
# from the registry below, which each shell writes for itself - no process can
# read another process's console title, so naming has to be cooperative.

function _ai-state-dir {
    if (-not (Test-Path -LiteralPath $script:AiStateDir)) {
        New-Item -ItemType Directory -Force -Path $script:AiStateDir -ErrorAction SilentlyContinue | Out-Null
    }
    return $script:AiStateDir
}

function _ai-json-read {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @{} }
    try {
        $o = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $h = @{}
        foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value }
        return $h
    } catch { return @{} }
}

# Written from many shells at once, so serialise on a named mutex and swap the
# file in atomically. A failed write is never fatal - it only costs a label.
#
# The swap is retried: readers open the destination with FileShare.ReadWrite
# but not Delete, so a rename that lands while a panel or status line is
# mid-read fails with "file already exists". Readers are constant on this box
# (N panels, N status lines), which is how nine *.tmp files piled up in the
# state dir. On final failure the tmp is removed so litter cannot accumulate.
function _ai-json-write {
    param([string]$Path, [hashtable]$Data)
    $mutex = $null
    $owned = $false
    $tmp = "$Path.$PID.tmp"
    try {
        $mutex = New-Object System.Threading.Mutex($false, "Local\AIAgentsState-$([Security.Principal.WindowsIdentity]::GetCurrent().User.Value)")
        try { $owned = $mutex.WaitOne(1500) }
        catch [System.Threading.AbandonedMutexException] { $owned = $true }   # previous owner died; we hold it now
        if (-not $owned) { return }   # somebody else is mid-write for >1.5 s; skip rather than race
        ($Data | ConvertTo-Json -Depth 6 -Compress) | Set-Content -LiteralPath $tmp -Encoding utf8 -ErrorAction Stop -WhatIf:$false -Confirm:$false
        $done = $false
        for ($try = 0; $try -lt 12 -and -not $done; $try++) {
            try { [System.IO.File]::Move($tmp, $Path, $true); $done = $true }
            catch { Start-Sleep -Milliseconds 25 }
        }
        if (-not $done) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        # Sweep stale tmp files left by earlier failures (any pid, older than 60 s).
        $dir = Split-Path -Parent $Path
        $leaf = Split-Path -Leaf $Path
        foreach ($old in (Get-ChildItem -LiteralPath $dir -Filter "$leaf.*.tmp" -ErrorAction SilentlyContinue)) {
            if ($old.LastWriteTime -lt (Get-Date).AddSeconds(-60)) { Remove-Item -LiteralPath $old.FullName -Force -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false }
        }
    } catch {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    } finally {
        if ($mutex) { if ($owned) { try { $mutex.ReleaseMutex() } catch { } }; $mutex.Dispose() }
    }
}

# One Get-Process for every live pid -> start-time ticks (as a string, see the
# prune comment in Register-AiTab). Replaces a Get-Process per registry key.
function _ai-live-starts {
    $h = @{}
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        try { $h[[int]$p.Id] = "$($p.StartTime.Ticks)" } catch { $h[[int]$p.Id] = '' }
    }
    return $h
}

# Which shell owns this console? Usually $PID itself, but `tabname` can be run
# from a nested shell, and naming must still land on the tab. Walks up a few
# levels with single-process queries rather than a full snapshot - this runs at
# profile load, so it has to stay cheap.
$script:AiMyTabPid = $null
function _ai-my-tab-pid {
    # The tab is the OUTERMOST shell whose parent is the terminal itself - not
    # the first shell that happens to own a console, which is what a nested
    # shell (an AI's tool shell running a launcher, a script) looks like. Only
    # when no terminal is anywhere above us does a console-owning shell count.
    #
    # One snapshot (~100 ms) instead of up to a dozen single-row WMI queries
    # (~75 ms each), and the answer cannot change for the life of this process,
    # so it is computed once. The creation-time guard defeats PID reuse.
    if ($script:AiMyTabPid) { return $script:AiMyTabPid }
    $procs = Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CreationDate -ErrorAction SilentlyContinue
    $byId = @{}; $kids = @{}
    foreach ($p in $procs) {
        $byId[[int]$p.ProcessId] = $p
        $up = [int]$p.ParentProcessId
        if (-not $kids.ContainsKey($up)) { $kids[$up] = [System.Collections.Generic.List[object]]::new() }
        $kids[$up].Add($p)
    }
    $answer = $PID
    if ($byId.ContainsKey($PID)) {
        $anc = _ai-ancestors -Map $byId -ProcessId $PID
        $root = _ai-tab-root -Map $byId -Kids $kids -Ancestors $anc -Self $byId[$PID]
        if ($root) { $answer = [int]$root.Pid }
    }
    $script:AiMyTabPid = $answer
    return $answer
}

function Register-AiTab {
    <#
    .SYNOPSIS
      Record this shell in the tab registry so other sessions can label it.
    .DESCRIPTION
      Called automatically when the profile loads. Pass -Name to rename; that is
      what `tabname` does.
    #>
    [CmdletBinding()]
    param([string]$Name, [int]$TabPid = $PID)

    [void](_ai-state-dir)
    $tabs = _ai-json-read $script:AiTabsFile

    # Drop entries whose process is gone or whose pid has been recycled.
    # Start is compared as a STRING: ticks are ~6.4e17, and JSON round-trips a
    # number that large through a double, which is only exact to 2^53. Comparing
    # numerically silently failed for every entry and wiped the registry.
    $starts = _ai-live-starts
    $live = @{}
    foreach ($k in $tabs.Keys) {
        $entry = $tabs[$k]
        $st = $starts[[int]$k]
        if ($st -and $entry.Start -and ("$($entry.Start)" -eq $st)) { $live[$k] = $entry }
    }

    $meStart = $starts[[int]$TabPid]
    if (-not $meStart) { return }
    $key = "$TabPid"
    $existing = $live[$key]
    $finalName =
        if ($Name) { $Name }
        elseif ($existing -and $existing.Name) { $existing.Name }
        else { $null }

    $live[$key] = [pscustomobject]@{
        Name    = $finalName
        Start   = $meStart   # string: see the prune comment above
        Cwd     = (Get-Location).Path
        Host    = $env:WT_SESSION ? 'wt' : 'console'
        Session = $env:AI_TAB          # set by Start-AiTab; pairs a pane with its panel
        AiShell = [bool]$env:AI_TAB
    }
    _ai-json-write $script:AiTabsFile $live
}

function Set-AiTabName {
    <#
    .SYNOPSIS
      Name this terminal tab. The name becomes the group heading wherever agents
      are listed, including the Claude Code status line.
    .EXAMPLE
      tabname "Build verification"
    #>
    [CmdletBinding()]
    param([Parameter(ValueFromRemainingArguments)][string[]]$Name)

    $tabPid = _ai-my-tab-pid
    $n = ($Name -join ' ').Trim()
    if (-not $n) {
        $tabs = _ai-json-read $script:AiTabsFile
        $cur = $tabs["$tabPid"]
        if ($cur -and $cur.Name) { Write-Host "this tab is '$($cur.Name)' (pwsh $tabPid)" -ForegroundColor DarkGray }
        else { Write-Host "this tab is unnamed (pwsh $tabPid). usage: tabname <name>" -ForegroundColor DarkGray }
        return
    }

    # Set the real tab title too, so Windows Terminal shows the same name.
    try { $Host.UI.RawUI.WindowTitle = $n } catch { }
    Register-AiTab -Name $n -TabPid $tabPid
    Write-Host "tab named '$n' (pwsh $tabPid)" -ForegroundColor DarkGray
}

function Get-AiTab {
    <#.SYNOPSIS The tab registry: shells that have registered, with their names.#>
    [CmdletBinding()]
    param()
    $tabs = _ai-json-read $script:AiTabsFile
    $starts = _ai-live-starts
    foreach ($k in $tabs.Keys) {
        $e = $tabs[$k]
        $st = $starts[[int]$k]
        if (-not $st) { continue }
        if ($e.Start -and ("$($e.Start)" -ne $st)) { continue }
        [pscustomobject]@{
            Pid = [int]$k; Name = $e.Name; Cwd = $e.Cwd; Host = $e.Host
            Session = $e.Session; AiShell = [bool]$e.AiShell
            IsMine = ([int]$k -eq $PID)
        }
    }
}

# ---------------------------------------------------------------------------
# Session protection
# ---------------------------------------------------------------------------
# Another Claude/Codex must not be able to kill a session that is doing real
# work. Two layers: (1) any agent with a live terminal tab is interactive and
# hard-protected; (2) an explicit protect list, so a headless worker can also
# mark itself do-not-kill. Every kill path in this module honours both.
#
# protected.json is COOPERATIVE, not a security boundary: it lives in a
# user-writable folder and only stops well-behaved tools from killing each
# other's work. The ownership check (_ai-owner-is-me) is what limits kills.

$script:AiProtectFile = Join-Path $script:AiStateDir 'protected.json'

function Get-AiProtectedPid {
    <#.SYNOPSIS Pids explicitly marked do-not-kill (live ones only).#>
    [CmdletBinding()] param()
    $h = _ai-json-read $script:AiProtectFile
    $starts = _ai-live-starts
    $out = @{}
    foreach ($k in $h.Keys) {
        $e = $h[$k]; $pidN = [int]$k
        $st = $starts[$pidN]
        if ($st -and $e.Start -and ("$($e.Start)" -eq $st)) { $out[$pidN] = $e }
    }
    return $out
}

function Protect-AiSession {
    <#
    .SYNOPSIS
      Mark a process (default: this shell's whole chain up to the tab) do-not-kill.
    .DESCRIPTION
      Called automatically at profile load for every interactive session, so no
      other agent's cleanup can end it. Keyed by pid + start time, so a recycled
      pid never inherits protection.
    #>
    # NOTE: the parameter used to be called $Pid. That silently shadows the
    # automatic $PID inside the function, so the default "protect my own chain"
    # path computed zero targets and wrote {} on every import: the protect layer
    # was a no-op for as long as it existed. -Pid still works, as an alias.
    [CmdletBinding()] param([Alias('Pid')][int[]]$ProcessId, [string]$Reason = 'interactive session')
    [void](_ai-state-dir)
    $h = _ai-json-read $script:AiProtectFile
    $starts = _ai-live-starts
    # prune dead / recycled entries as we go
    $live = @{}
    foreach ($k in $h.Keys) {
        $e = $h[$k]; $st = $starts[[int]$k]
        if ($st -and $e.Start -and ("$($e.Start)" -eq $st)) { $live[$k] = $e }
    }
    $targets = if ($ProcessId) { $ProcessId } else {
        # this process and every ancestor up to (and including) the tab shell
        $procs = Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name,CreationDate -ErrorAction SilentlyContinue
        $map = @{}; foreach ($x in $procs) { $map[[int]$x.ProcessId] = $x }
        @($PID) + @(_ai-ancestors -Map $map -ProcessId $PID | ForEach-Object { [int]$_.ProcessId })
    }
    foreach ($t in $targets) {
        $st = $starts[[int]$t]
        if (-not $st) { continue }
        # Start is a STRING for the same reason as in the tab registry.
        $live["$t"] = [pscustomobject]@{ Start = $st; Reason = $Reason; At = (Get-Date).ToString('o') }
    }
    _ai-json-write $script:AiProtectFile $live
}

function Unprotect-AiSession {
    <#.SYNOPSIS Remove pids from the explicit do-not-kill list.#>
    [CmdletBinding()] param([Parameter(Mandatory)][Alias('Pid')][int[]]$ProcessId)
    $h = _ai-json-read $script:AiProtectFile
    foreach ($t in $ProcessId) { $h.Remove("$t") }
    _ai-json-write $script:AiProtectFile $h
}

# Get-Process refuses a process whose termination has begun (exit code set) even
# while Win32_Process still lists it because its threads are stuck in the
# kernel. False means the process is stuck exiting, not that it is gone.
function _ai-process-live {
    param([int]$ProcessId)
    return [bool](Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)
}

# The conhost/OpenConsole pid that hosts a process's console, or 0. Windows
# records it per process, so it survives a broken parent chain (sudo --inline
# runs the elevated shell under a transient sudo that exits at once, and a tab
# shell can exit while its claude keeps the console). Limited-query access
# works across integrity levels.
function _ai-console-host {
    param([int]$ProcessId)
    if (-not ('AIAgents.ConsoleHost' -as [type])) {
        Add-Type -Namespace AIAgents -Name ConsoleHost -MemberDefinition @'
[DllImport("ntdll.dll")] public static extern int NtQueryInformationProcess(System.IntPtr h, int cls, out System.IntPtr info, int len, out int ret);
[DllImport("kernel32.dll")] public static extern System.IntPtr OpenProcess(int access, bool inherit, int pid);
[DllImport("kernel32.dll")] public static extern bool CloseHandle(System.IntPtr h);
'@
    }
    $h = [AIAgents.ConsoleHost]::OpenProcess(0x1000, $false, $ProcessId)   # PROCESS_QUERY_LIMITED_INFORMATION
    if ($h -eq [IntPtr]::Zero) { return 0 }
    try {
        $v = [IntPtr]::Zero; $n = 0
        # 49 = ProcessConsoleHostProcess; the low two bits are flags
        if ([AIAgents.ConsoleHost]::NtQueryInformationProcess($h, 49, [ref]$v, [IntPtr]::Size, [ref]$n) -ne 0) { return 0 }
        return [int](([int64]$v) -band -4)
    } finally { [void][AIAgents.ConsoleHost]::CloseHandle($h) }
}

# The one predicate every kill path asks. An agent object OR a raw pid.
function Test-AiProtected {
    [CmdletBinding()] param([object]$Agent, [int]$ProcessId, [hashtable]$ProtectList)
    if (-not $ProtectList) { $ProtectList = Get-AiProtectedPid }
    if ($Agent) {
        if ($Agent.IsSelfChain) { return $true }
        # a live terminal tab == an interactive session doing work
        if ($Agent.Origin -eq 'tty' -or $Agent.TabPid) { return $true }
        if ($ProtectList.ContainsKey([int]$Agent.Pid)) { return $true }
        return $false
    }
    if ($ProcessId) { return $ProtectList.ContainsKey([int]$ProcessId) }
    return $false
}

# ---------------------------------------------------------------------------
# Process walking
# ---------------------------------------------------------------------------

# Ancestors nearest-first. The creation-time guard defeats PID reuse: a real
# parent cannot have started after its child.
function _ai-ancestors {
    param([hashtable]$Map, [int]$ProcessId)
    $out = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    $cur = $ProcessId
    for ($i = 0; $i -lt 32; $i++) {
        if (-not $Map.ContainsKey($cur)) { break }
        $me = $Map[$cur]
        $up = [int]$me.ParentProcessId
        if ($up -le 0 -or $seen.ContainsKey($up) -or -not $Map.ContainsKey($up)) { break }
        $parent = $Map[$up]
        if ($parent.CreationDate -and $me.CreationDate -and $parent.CreationDate -gt $me.CreationDate) { break }
        $out.Add($parent); $seen[$up] = $true; $cur = $up
    }
    return $out
}

# The owning tab = the OUTERMOST shell in the chain that owns a terminal, either
# because Windows Terminal is its parent or because it has its own conhost
# window. Taking the outermost matters: a nested `pwsh` run by an agent's shell
# tool must resolve to the tab, not to itself.
function _ai-tab-root {
    param([hashtable]$Map, [hashtable]$Kids, $Ancestors, [object]$Self)
    # The hosted interactive shell is the tab root even though a Node ConPTY
    # host and an outer PowerShell now sit between it and Windows Terminal.
    foreach ($p in (@($Self) + @($Ancestors))) {
        if ($p.Name -match '^pwsh\.exe$' -and "$($p.CommandLine)" -match 'aipwsh-init\.ps1.*-NoPanel') {
            return @{Pid=[int]$p.ProcessId;Kind='wt'}
        }
    }
    $best = $null
    $bestKind = $null
    foreach ($p in (@($Self) + @($Ancestors))) {
        if ($p.Name -notmatch $script:AiShellNames) { continue }
        $up = [int]$p.ParentProcessId
        $parentName = if ($Map.ContainsKey($up)) { "$($Map[$up].Name)" } else { '' }
        if ($parentName -match '^(WindowsTerminal|explorer)\.exe$') {
            $best = [int]$p.ProcessId; $bestKind = 'wt'
        } elseif (@($Kids[[int]$p.ProcessId]) | Where-Object { $_.Name -match '^(conhost|openconsole)\.exe$' }) {
            # A hidden conhost is not a terminal anybody can see. The scheduler
            # daemon, its job shells (-EncodedCommand, spawned by WMI / the task
            # scheduler / a hidden launcher) and anything marked AIAGENTS_SILENT
            # own a console but are NOT interactive tabs; treating them as tabs
            # made every agent a silent job spawned "interactive" - unkillable
            # by Stop-AiAgent and never an orphan.
            if ($parentName -match '^(WmiPrvSE|svchost|taskeng|services|wscript|cscript)\.exe$') { continue }
            if ("$($p.CommandLine)" -match '-EncodedCommand|-ec\s|AIAGENTS_SILENT|-WindowStyle\s+Hidden') { continue }
            $best = [int]$p.ProcessId; $bestKind = 'console'
        }
    }
    if ($best) { return @{ Pid = $best; Kind = $bestKind } }
    return $null
}

# Flags live in the argument list, not inside a quoted prompt. Strip quoted
# spans first or a prompt that merely mentions "codex exec" looks like one.
function _ai-unquoted {
    param([string]$CommandLine)
    if (-not $CommandLine) { return '' }
    return ($CommandLine -replace '"[^"]*"', ' ' -replace "'[^']*'", ' ')
}

function _ai-short-task {
    param([string]$CommandLine)
    if (-not $CommandLine) { return $null }
    $m = [regex]::Match($CommandLine, '(?:\s-p\s+|--print\s+|--prompt\s+|\bexec\s+)(?:"([^"]{4,})"|''([^'']{4,})''|(\S{8,}))')
    if (-not $m.Success) { return $null }
    $t = @($m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value) | Where-Object { $_ } | Select-Object -First 1
    if (-not $t) { return $null }
    $t = ($t -replace '\s+', ' ').Trim()
    if ($t -match '^-') { return $null }
    return $t
}

# ---------------------------------------------------------------------------
# Windows Terminal tab titles
# ---------------------------------------------------------------------------
# No process can read another process's console title, but the terminal draws
# every tab's title on screen, and UI Automation can read what is drawn. Codex
# puts "<thread name> | <cwd>" there; Claude Code puts its session name there.
# That is how a Codex tab gets its real name even though Codex has no hook.

$script:AiWtTitles = $null
$script:AiWtTitlesAt = [datetime]::MinValue
$script:AiWtTitlesFile = Join-Path $script:AiStateDir 'wt-titles.json'

function Get-AiTerminalTitle {
    <#.SYNOPSIS Every tab title Windows Terminal is showing, window by window, in tab order.#>
    [CmdletBinding()]
    param([int]$CacheSec = 30)
    # In-process cache first (empty results count: an empty answer re-walked
    # UI Automation on every call before), then the shared file cache, so a
    # fresh process (status line, tool shell) skips the UIA walk entirely.
    if ($null -ne $script:AiWtTitles -and ((Get-Date) - $script:AiWtTitlesAt).TotalSeconds -lt $CacheSec) { return $script:AiWtTitles }
    if ($CacheSec -gt 0 -and (Test-Path -LiteralPath $script:AiWtTitlesFile)) {
        try {
            $f = Get-Item -LiteralPath $script:AiWtTitlesFile
            if (((Get-Date) - $f.LastWriteTime).TotalSeconds -lt $CacheSec) {
                $cached = @(Get-Content -LiteralPath $script:AiWtTitlesFile -Raw | ConvertFrom-Json)
                $script:AiWtTitles = $cached; $script:AiWtTitlesAt = $f.LastWriteTime
                return $cached
            }
        } catch { }
    }
    $out = @()
    try {
        # The window handle comes from Get-Process (MainWindowHandle): no
        # user32 P/Invoke, so no C# compile (~1 s) in every fresh process.
        # Only the 23 ms UIAutomation assembly load remains.
        $wins = @(Get-Process WindowsTerminal -ErrorAction SilentlyContinue | ForEach-Object { $_.MainWindowHandle } | Where-Object { $_ -ne 0 -and $_ -ne [IntPtr]::Zero })
        if ($wins) {
            Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes -ErrorAction Stop
            $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
            $w = 0
            foreach ($h in $wins) {
                $w++
                try {
                    $tabs = ([System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$h)).FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)
                    $i = 0
                    foreach ($t in $tabs) { $i++; $out += [pscustomobject]@{ Window = $w; Index = $i; Title = "$($t.Current.Name)" } }
                } catch { }
            }
        }
    } catch { }
    $script:AiWtTitles = $out
    $script:AiWtTitlesAt = Get-Date
    try {
        [void](_ai-state-dir)
        ($out | ConvertTo-Json -Compress -AsArray) | Set-Content -LiteralPath "$($script:AiWtTitlesFile).$PID.tmp" -Encoding utf8 -ErrorAction Stop
        [System.IO.File]::Move("$($script:AiWtTitlesFile).$PID.tmp", $script:AiWtTitlesFile, $true)
    } catch { Remove-Item -LiteralPath "$($script:AiWtTitlesFile).$PID.tmp" -Force -ErrorAction SilentlyContinue }
    return $out
}

# Strip the glyphs Claude Code prefixes ("◑ ", "✳ ") and the " | <cwd>" suffix
# Codex appends, leaving the name itself.
function _ai-clean-title {
    param([string]$T)
    $t = $T -replace '^[^\p{L}\p{N}\[\(]+', ''      # leading symbols/glyphs
    $t = $t -replace '\s*\|\s*[A-Za-z]:\\.*$', ''  # " | <drive>:\..." cwd suffix
    return $t.Trim()
}

function _ai-tab-name-map {
    param([object[]]$Results, [object[]]$Registry, [hashtable]$Sidecars)
    # Only sources tied to an exact tab or child PID may name that tab. A Codex
    # thread-list row has no PID; Windows Terminal exposes titles without tab
    # PIDs. Neither may be joined by cwd, recency, or screen position.
    $names = @{}
    foreach ($t in $Registry) { if ($t.Name) { $names[[int]$t.Pid] = "$($t.Name)" } }
    foreach ($tabPid in @($Results | Where-Object { $_.TabPid } | Select-Object -ExpandProperty TabPid -Unique)) {
        if ($names[$tabPid]) { continue }
        $hosted = @($Results | Where-Object { $_.TabPid -eq $tabPid -and $_.Kind -eq 'agent' -and $_.ParentPid -eq $tabPid })
        if (-not $hosted) { $hosted = @($Results | Where-Object { $_.TabPid -eq $tabPid -and $_.Kind -eq 'agent' } | Sort-Object Started | Select-Object -First 1) }
        foreach ($a in $hosted) {
            if ($a.Brand -eq 'claude') {
                $o = $Sidecars["claude-$($a.Pid)"]
                if ($o -and $o.session_name) { $names[$tabPid] = "$($o.session_name)"; break }
            }
        }
    }
    foreach ($t in $Registry) {
        if (-not $names[$t.Pid] -and $t.Cwd) { $names[[int]$t.Pid] = (Split-Path -Leaf $t.Cwd) }
    }
    return $names
}

# ---------------------------------------------------------------------------
# Which model is each agent actually running?
# ---------------------------------------------------------------------------
# Three sources, most certain first:
#   1. an explicit --model / -m / -c model=... on the command line
#   2. a sidecar the brand's own status line wrote for that pid. Claude Code
#      tells its status line the exact model on every update; that script
#      records it under models\claude-<pid>.json, so an interactive session
#      whose model was switched with /model still reports correctly.
#   3. the brand's configured default (settings.json for claude, config.toml
#      for codex). A per-session override would show on the command line and be
#      caught by step 1, so the default is shown plainly, no guess marker.
# All three pass through _ai-model-pretty for one consistent label.

$script:AiModelDir = Join-Path $script:AiStateDir 'models'
$script:AiModelDefaults = $null

function _ai-model-defaults {
    if ($script:AiModelDefaults) { return $script:AiModelDefaults }
    $d = @{}
    try {
        $cs = Join-Path $env:USERPROFILE '.claude\settings.json'
        if (Test-Path -LiteralPath $cs) { $m = (Get-Content -LiteralPath $cs -Raw | ConvertFrom-Json).model; if ($m) { $d['claude'] = "$m" } }
    } catch { }
    try {
        $home0 = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
        $ct = Join-Path $home0 'config.toml'
        if (Test-Path -LiteralPath $ct) {
            # top-level `model = "..."` only: stop at the first [section]
            foreach ($line in (Get-Content -LiteralPath $ct)) {
                if ($line -match '^\s*\[') { break }
                if ($line -match '^\s*model\s*=\s*"([^"]+)"') { $d['codex'] = $Matches[1]; break }
            }
        }
    } catch { }
    $script:AiModelDefaults = $d
    return $d
}

# One consistent label for a model, whatever form we found it in: a raw id
# (claude-opus-5-5), a short alias (sonnet), or a status-line display name
# (Opus 5 (1M context)). Anthropic families become "Family X.Y"; a value that is
# already friendly, or from another vendor (gpt-6-luna, gemini-...), is kept.
function _ai-model-families {
    $defaults = @('Opus', 'Sonnet', 'Haiku')
    $path = Join-Path $env:LOCALAPPDATA 'AIAgents\config.json'
    $config = _ai-json-read -Path $path
    if (-not $config.ContainsKey('modelFamilies')) { return $defaults }
    $families = $config['modelFamilies']
    if ($families -isnot [array] -or $families.Count -eq 0) { return $defaults }
    foreach ($family in $families) {
        if ($family -isnot [string] -or [string]::IsNullOrEmpty($family)) { return $defaults }
    }
    return [string[]]$families
}

function _ai-model-pretty {
    param([string]$Model)
    if (-not $Model) { return $null }
    $m = "$Model".Trim().TrimEnd('?').Trim()
    if (-not $m) { return $null }
    # already a friendly display label (has a space, or a capitalised family)? keep.
    $families = @(_ai-model-families)
    $familyPattern = (($families | ForEach-Object { [regex]::Escape($_) }) -join '|')
    if ($m -match '\s' -or $m -cmatch "^($familyPattern)\b") { return $m }
    $low = ($m.ToLower() -replace '^(anthropic[./]|claude-)', '') -replace '-\d{8}$', ''
    $familyPattern = (($families | ForEach-Object { [regex]::Escape($_.ToLowerInvariant()) }) -join '|')
    $mm = [regex]::Match($low, "^($familyPattern)(?:-?v?(\d+(?:[-.]\d+)*))?$")
    if ($mm.Success) {
        $fam = (Get-Culture).TextInfo.ToTitleCase($mm.Groups[1].Value)
        $ver = $mm.Groups[2].Value -replace '-', '.'
        return $(if ($ver) { "$fam $ver" } else { $fam })
    }
    return $m
}

function _ai-model-of {
    param([string]$Brand, [int]$ProcessId, [string]$CommandLine)
    $raw = $null

    # 1. explicit on the command line
    $flags = _ai-unquoted $CommandLine
    $m = [regex]::Match($flags, '(?:--model|-m)[\s=]+([^\s"'']+)')
    if ($m.Success) { $raw = $m.Groups[1].Value }
    if (-not $raw) {
        $m = [regex]::Match($CommandLine, '-c\s+model=\"?([^\s"'']+)')
        if ($m.Success) { $raw = $m.Groups[1].Value }
    }

    # 2. sidecar from the brand's own status line (directory read once per call)
    if (-not $raw) {
        $key = "$Brand-$ProcessId"
        if ($null -ne $script:AiSidecars) {
            $o = $script:AiSidecars[$key]
            if ($o -and $o.model) { $raw = "$($o.model)" }
        } else {
            $side = Join-Path $script:AiModelDir "$key.json"
            if (Test-Path -LiteralPath $side) {
                try {
                    $o = Get-Content -LiteralPath $side -Raw | ConvertFrom-Json
                    if ($o.model) { $raw = "$($o.model)" }
                } catch { }
            }
        }
    }

    # 3. configured default (a per-session override would appear on the command
    #    line and be caught by step 1)
    if (-not $raw) {
        $d = _ai-model-defaults
        if ($d[$Brand]) { $raw = "$($d[$Brand])" }
    }

    return (_ai-model-pretty $raw)
}

# Sidecars for pids that no longer exist are noise; sweep them occasionally.
$script:AiModelPrunedAt = [datetime]::MinValue
function _ai-model-prune {
    param([hashtable]$LivePids)
    if (-not (Test-Path -LiteralPath $script:AiModelDir)) { return }
    # A partial snapshot must never delete live sessions' sidecars (same guard
    # as the lineage memo), and once a minute is plenty.
    if (-not $LivePids -or $LivePids.Count -lt 20) { return }
    if (((Get-Date) - $script:AiModelPrunedAt).TotalSeconds -lt 60) { return }
    $script:AiModelPrunedAt = Get-Date
    Get-ChildItem -LiteralPath $script:AiModelDir -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.BaseName -match '-(\d+)$' -and -not $LivePids.ContainsKey([int]$Matches[1])) {
            Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------------------------------------------------------------------------
# Lineage memo
# ---------------------------------------------------------------------------
# Windows does not re-parent orphans, so when an intermediate shell exits the
# ancestry chain breaks and a codex agent stops being attributable to the claude
# session that launched it. We therefore remember what we resolved while the
# chain was intact, keyed by pid + start time so a recycled pid cannot inherit
# somebody else's parentage.

function _ai-lineage-load {
    # lineage.json is user-writable; its TabPid/OrphanOf feed orphan and
    # protection decisions, which lead to kills. Elevated: ignore it.
    if (_ai-is-elevated) { return @{} }
    $h = _ai-json-read $script:AiLineageFile
    return $h
}

function _ai-lineage-save {
    param([hashtable]$Memo, [hashtable]$LivePids)
    if (_ai-is-elevated) { return }   # never loaded it, so never overwrite it
    # Prune only entries whose pid is provably gone. If the live-pid set looks
    # partial (a failed or truncated enumeration during a resource storm), keep
    # everything: a stale entry costs bytes, a dropped one loses a session's tab.
    if (-not $LivePids -or $LivePids.Count -lt 20) { return }
    $keep = @{}
    foreach ($k in $Memo.Keys) {
        $e = $Memo[$k]
        $procId = [int]($k -split '\|')[0]
        if ($LivePids.ContainsKey($procId)) { $keep[$k] = $e }
    }
    if ($Memo.Count -gt 0 -and $keep.Count -eq 0) { return }   # never wipe the whole memo in one pass
    [void](_ai-state-dir)
    _ai-json-write $script:AiLineageFile $keep
}

# ---------------------------------------------------------------------------
# Enumeration
# ---------------------------------------------------------------------------

function Get-AiAgent {
    <#
    .SYNOPSIS
      Every AI agent process on this machine, whatever brand, whoever launched it,
      grouped by the terminal tab that owns it.
    .PARAMETER All
      Include each brand's internal helpers and the shell/tool processes agents spawn.
    .PARAMETER Here
      Only agents belonging to this tab.
    .PARAMETER Detached
      Only agents with no terminal anywhere in their ancestry.
    .EXAMPLE
      Get-AiAgent -Here | Format-Table Pid,Brand,Origin,Age,Task
    #>
    [CmdletBinding()]
    param(
        [string[]]$Brand,
        [switch]$All,
        [switch]$IncludeSystem,
        [switch]$Here,
        [switch]$Detached,
        [switch]$Orphans,
        # Serve rows from the shared snapshot (%LOCALAPPDATA%\AIAgents\agents.json)
        # when it is younger than -MaxAgeSec, instead of walking the process
        # table. Panels and the status line use this so N consumers do not each
        # redo the fleet-wide work. Falls back to a live walk (which refreshes
        # the snapshot) when the file is missing, stale, or -All was asked.
        [switch]$Cached,
        [int]$MaxAgeSec = 30,
        # Walk the live process table, bypassing every cache file. Kill paths
        # (Stop-AiAgent) use this so no stale or forged row can steer a kill.
        [switch]$NoCache
    )

    if ($Cached -and -not $NoCache -and -not $All -and -not $IncludeSystem) {
        $rows = _ai-snapshot-read -MaxAgeSec $MaxAgeSec
        if ($null -ne $rows) {
            $myTab = _ai-my-tab-pid
            $out = foreach ($r in $rows) {
                if ($Brand -and $r.Brand -notin $Brand) { continue }
                if ($Orphans -and -not $r.Orphan) { continue }
                if ($Here -and $r.TabPid -ne $myTab) { continue }
                if ($Detached -and $r.Origin -eq 'tty') { continue }
                $r.IsMyTab = ($null -ne $r.TabPid -and $r.TabPid -eq $myTab)
                $r.IsSelfChain = ($r.Pid -eq $PID)   # the snapshot cannot know our chain; the tab check above is what matters
                $r
            }
            return @($out)
        }
    }

    $rules = _ai-rules-cached
    $prefilter = $script:AiRulePrefilter

    $procs = Get-AiProcessSnapshot -NoCache:$NoCache
    # Keep the snapshot briefly so Get-AiTabProcess, called right after this by
    # the panel, does not walk the whole process table a second time.
    $script:AiLastProcs = $procs
    $script:AiLastProcsAt = Get-Date
    [void](_ai-sidecars-load)
    $byPid = @{}
    $kids = @{}
    $livePids = @{}
    foreach ($p in $procs) {
        $id = [int]$p.ProcessId
        $byPid[$id] = $p
        $livePids[$id] = $true
        $up = [int]$p.ParentProcessId
        if (-not $kids.ContainsKey($up)) { $kids[$up] = [System.Collections.Generic.List[object]]::new() }
        $kids[$up].Add($p)
    }

    $myAnc = _ai-ancestors -Map $byPid -ProcessId $PID
    $myTabInfo = _ai-tab-root -Map $byPid -Kids $kids -Ancestors $myAnc -Self $byPid[$PID]
    $myTab = if ($myTabInfo) { $myTabInfo.Pid } else { $null }
    $myChain = @{ $PID = $true }
    foreach ($a in $myAnc) { $myChain[[int]$a.ProcessId] = $true }
    $now = Get-Date

    # Pass 1: brand and classify. Kind depends on the process alone.
    $brandOf = @{}; $kindOf = @{}; $sysOf = @{}; $agentSet = @{}
    $panelPids = @{}
    foreach ($p in $procs) { if ("$($p.CommandLine)" -match 'AIAgents\\panes\\tab-\d+-panel\.ps1') { $panelPids[[int]$p.ProcessId] = $true } }
    foreach ($p in $procs) {
        $name = "$($p.Name)"
        $hay = "$($p.ExecutablePath) $($p.CommandLine)"
        if (($name -notmatch $prefilter) -and ($hay -notmatch $prefilter)) { continue }
        # Our own quota probe (codex app-server on stdio, ~2s). Started by a
        # panel, or so new that CIM has no command line for it yet.
        if ($name -eq 'codex.exe') {
            if ($panelPids.ContainsKey([int]$p.ParentProcessId)) { continue }
            if (-not $p.CommandLine -and $p.CreationDate -and ((Get-Date) - $p.CreationDate).TotalSeconds -lt 8) { continue }
        }
        $isCarrier = $name -match $script:AiCarrierNames
        foreach ($r in $rules) {
            $hit = ($name -match $r.Exe) -or ($hay -match $r.Cmd)
            if ($hit -and $r.Brand -eq 'ai?' -and $isCarrier) { $hit = $false }
            if (-not $hit) { continue }
            $id = [int]$p.ProcessId
            $brandOf[$id] = $r
            $kindOf[$id] = if ($r.Helper -and "$name $($p.CommandLine)" -match $r.Helper) { 'helper' } else { 'agent' }
            $sysOf[$id] = ($hay -match $script:AiSystemPattern)
            if ($kindOf[$id] -eq 'agent' -and -not $sysOf[$id]) { $agentSet[$id] = $true }
            break
        }
    }

    # Pass 2: nearest owning agent for every process, memoized (O(n)).
    $ownerOf = @{}
    foreach ($p in $procs) {
        $path = [System.Collections.Generic.List[int]]::new()
        $cur = [int]$p.ProcessId
        $ans = 0
        for ($guard = 0; $guard -lt 64; $guard++) {
            if ($ownerOf.ContainsKey($cur)) { $ans = $ownerOf[$cur]; break }
            if (-not $byPid.ContainsKey($cur)) { $ans = 0; break }
            $path.Add($cur)
            $me = $byPid[$cur]
            $up = [int]$me.ParentProcessId
            if ($up -le 0 -or -not $byPid.ContainsKey($up)) { $ans = 0; break }
            $par = $byPid[$up]
            if ($par.CreationDate -and $me.CreationDate -and $par.CreationDate -gt $me.CreationDate) { $ans = 0; break }
            if ($agentSet.ContainsKey($up)) { $ans = $up; break }
            $cur = $up
        }
        foreach ($q in $path) { if (-not $ownerOf.ContainsKey($q)) { $ownerOf[$q] = $ans } }
    }

    $memo = _ai-lineage-load
    $memoDirty = $false

    # Pass 3: build rows.
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $procs) {
        $id = [int]$p.ProcessId
        $rule = $brandOf[$id]
        $kind = $kindOf[$id]

        if (-not $rule) {
            if (-not $All) { continue }
            $o = $ownerOf[$id]
            if (-not $o) { continue }
            $rule = $brandOf[$o]
            $kind = 'tool'
        }
        if ($sysOf[$id] -and -not $IncludeSystem) { continue }
        if ($Brand -and $rule.Brand -notin $Brand) { continue }
        # Stuck: termination has begun (an exit code is set) but its threads are
        # blocked in the kernel, so it never finishes exiting and nothing - an
        # admin, taskkill, WMI - can end it; only a reboot clears it. Seen: a
        # Codex rg.exe reading OneDrive, stuck for 9 days. It is SHOWN, flagged
        # UNKILLABLE, even in the default view: hiding it would misreport the
        # machine.
        $stuck = ($kind -ne 'tool') -and -not (_ai-process-live -ProcessId $id)
        if (-not $All -and $kind -ne 'agent' -and -not $stuck) { continue }

        $cl = "$($p.CommandLine)"
        $anc = _ai-ancestors -Map $byPid -ProcessId $id
        $startTicks = if ($p.CreationDate) { $p.CreationDate.Ticks } else { 0 }
        $memoKey = "$id|$startTicks"

        $tabInfo = _ai-tab-root -Map $byPid -Kids $kids -Ancestors $anc -Self $p
        $ownerPid = $ownerOf[$id]
        # No tab shell in the chain: ask Windows which console hosts the agent.
        # A Windows Terminal pane's OpenConsole means it is interactive in a tab,
        # not detached. A nested agent inherits its parent's console, so only
        # top-level agents are placed this way.
        if (-not $tabInfo -and $kind -eq 'agent' -and -not $ownerPid) {
            try {
                $ch = _ai-console-host -ProcessId $id
                $hp = if ($ch -and $byPid.ContainsKey($ch)) { $byPid[$ch] } else { $null }
                $wt = if ($hp) { $byPid[[int]$hp.ParentProcessId] } else { $null }
                if ($hp -and "$($hp.Name)" -match '^(OpenConsole|conhost)\.exe$' -and $wt -and "$($wt.Name)" -match '^WindowsTerminal\.exe$' -and
                    -not ($hp.CreationDate -and $p.CreationDate -and $hp.CreationDate -gt $p.CreationDate)) {
                    $tabInfo = @{ Pid = $ch; Kind = 'wt-console' }
                }
            } catch { }
        }
        $via = $null
        foreach ($a in $anc) {
            if ([int]$a.ProcessId -eq $ownerPid) { break }
            if ($a.Name -match '^(python|python3|py|node|wscript|cscript|deno|bun|ruby|perl)\.exe$') {
                $sm = [regex]::Match("$($a.CommandLine)", '([^\s"'']+\.(?:py|js|mjs|cjs|vbs|ts|rb|pl))')
                $leaf = if ($sm.Success) { Split-Path -Leaf $sm.Groups[1].Value } else { $null }
                $stem = $a.Name -replace '\.exe$', ''
                $via = if ($leaf) { "$stem $leaf" } else { $stem }
                break
            }
        }

        # Remember what the intact chain told us; fall back to the memo once an
        # intermediate shell has exited and taken the chain with it.
        $ownerBrand = if ($ownerPid -and $brandOf.ContainsKey($ownerPid)) { $brandOf[$ownerPid].Brand } else { $null }
        if ($ownerPid -or $tabInfo -or $via) {
            $rec = [pscustomobject]@{
                OwnerPid = $ownerPid; OwnerBrand = $ownerBrand
                TabPid = if ($tabInfo) { $tabInfo.Pid } else { 0 }
                TabKind = if ($tabInfo) { $tabInfo.Kind } else { $null }
                Via = $via
            }
            if (-not $memo.ContainsKey($memoKey)) { $memo[$memoKey] = $rec; $memoDirty = $true }
        } elseif ($memo.ContainsKey($memoKey)) {
            $rec = $memo[$memoKey]
            if ($rec.OwnerPid) { $ownerPid = [int]$rec.OwnerPid; $ownerBrand = $rec.OwnerBrand }
            if ($rec.TabPid) { $tabInfo = @{ Pid = [int]$rec.TabPid; Kind = $rec.TabKind } }
            if ($rec.Via) { $via = $rec.Via }
        }

        $under = if ($ownerPid -and $ownerBrand) { [pscustomobject]@{ Pid = $ownerPid; Brand = $ownerBrand } } else { $null }

        # Orphan: the process that started this one no longer exists. Windows
        # does not re-parent, so the ParentProcessId still points at a dead pid.
        # A launcher that finished on purpose looks the same as one that crashed,
        # so this is a flag for the human, not a verdict. OrphanOf names the agent
        # it used to belong to, when the lineage memo remembers one.
        $parentPid = [int]$p.ParentProcessId
        $launcherGone = ($parentPid -gt 4) -and (-not $byPid.ContainsKey($parentPid))
        # A top-level agent whose launcher exited is NOT an orphan when we still
        # know the tab it belongs to (Claude Code orphans its launcher shells by
        # design, and the lineage memo remembers the tab). Only a helper/tool with
        # a dead parent, or an agent nobody can place, is flagged for the human.
        $orphan = $launcherGone -and -not ($kind -eq 'agent' -and $tabInfo)
        $orphanOf = $null
        if ($orphan -and $ownerPid -and -not $byPid.ContainsKey($ownerPid)) { $orphanOf = "$ownerBrand $ownerPid" }
        if ($Orphans -and -not $orphan) { continue }

        $scheduled = [bool](@($anc) | Where-Object { $_.Name -match '^(svchost|taskeng|services|wscript|cscript)\.exe$' })

        # Launcher = the outermost script in the ancestry: the scheduled task's
        # .vbs, the top orchestrator .py. That is "who" a detached agent works for.
        $launcher = $null
        $launcherPid = 0
        foreach ($a in @($anc | Sort-Object { $_.CreationDate })) {
            if ($a.Name -match '^(python|python3|py|node|wscript|cscript|deno|bun|ruby|perl|pwsh|powershell)\.exe$') {
                $sm = [regex]::Match("$($a.CommandLine)", '([^\s"'']+\.(?:py|js|mjs|cjs|vbs|ts|rb|pl|ps1))')
                if ($sm.Success) { $launcher = Split-Path -Leaf $sm.Groups[1].Value; $launcherPid = [int]$a.ProcessId; break }
            }
        }
        $task = _ai-short-task $cl
        $flags = _ai-unquoted $cl

        $origin =
            if ($tabInfo) { 'tty' }
            elseif ($scheduled) { 'detached' }
            elseif ($flags -match '\s(-p|--print|exec|--headless)\b') { 'headless' }
            else { 'detached' }

        $tabPid = if ($tabInfo) { $tabInfo.Pid } else { $null }
        if ($Here -and $tabPid -ne $myTab) { continue }
        if ($Detached -and $origin -eq 'tty') { continue }

        $cpu = 0.0
        try { $cpu = [math]::Round((([double]$p.KernelModeTime + [double]$p.UserModeTime) / 1e7), 1) } catch { }
        $started = $p.CreationDate
        $age = if ($started) { $now - $started } else { [TimeSpan]::Zero }

        $results.Add([pscustomobject]@{
            PSTypeName  = 'Ai.Agent'
            Pid         = $id
            Brand       = $rule.Brand
            Color       = $rule.Color
            Kind        = $kind
            Origin      = $origin
            Under       = $under
            Via         = $via
            TabPid      = $tabPid
            TabKind     = if ($tabInfo) { $tabInfo.Kind } else { $null }
            TabName     = $null     # filled in below from the registry
            IsMyTab     = ($null -ne $tabPid -and $tabPid -eq $myTab)
            IsSelfChain = $myChain.ContainsKey($id)
            IsSystem    = [bool]$sysOf[$id]
            Name        = "$($p.Name)"
            Started     = $started
            Age         = $age
            CpuSec      = $cpu
            MemMB       = [math]::Round(([double]$p.WorkingSetSize / 1MB), 0)
            ParentPid   = [int]$p.ParentProcessId
            Task        = $task
            Launcher    = $launcher
            LauncherPid = $launcherPid
            Orphan      = $orphan
            OrphanOf    = $orphanOf
            Stuck       = $stuck
            For         = $null     # filled in below: the tab's name, or the launcher for detached work
            Model       = if ($kind -eq 'agent') { _ai-model-of -Brand $rule.Brand -ProcessId $id -CommandLine $cl } else { $null }
            Descendants = 0
            CommandLine = $cl
        })
    }
    _ai-model-prune -LivePids $livePids

    # Name every tab, automatically. In order of certainty:
    #   1. tabname (explicit, cooperative registry)
    #   2. the Claude session the tab hosts: its session_name, which is the same
    #      text Windows Terminal shows on the tab (from the status line sidecar)
    #   3. the shell's cwd leaf, if the shell registered
    #   4. pwsh <pid>
    # A Codex thread's cwd is shared by many sessions. Neither cwd nor the
    # position of a Windows Terminal title identifies its owning process.
    # The result is a real field on every agent (For), not a window label.
    $registry = @(Get-AiTab)
    $tabNames = _ai-tab-name-map -Results $results -Registry $registry -Sidecars $script:AiSidecars

    foreach ($r in $results) {
        if ($r.TabPid) {
            $r.TabName = if ($tabNames[$r.TabPid]) { $tabNames[$r.TabPid] } elseif ($r.TabKind -eq 'wt-console') { "terminal tab $($r.TabPid)" } else { "pwsh $($r.TabPid)" }
            $r.For = $r.TabName
        } else {
            $r.For = if ($r.Launcher) { $r.Launcher } elseif ($r.Via) { $r.Via } else { 'unknown launcher' }
        }
    }

    # Rolled-up child count per agent.
    $childCount = @{}
    foreach ($p in $procs) {
        $id = [int]$p.ProcessId
        if ($agentSet.ContainsKey($id)) { continue }
        $o = $ownerOf[$id]
        if ($o) { $childCount[$o] = 1 + ($childCount[$o] ?? 0) }
    }
    foreach ($r in $results) { if ($r.Kind -eq 'agent') { $r.Descendants = ($childCount[$r.Pid] ?? 0) } }

    if ($memoDirty) { _ai-lineage-save -Memo $memo -LivePids $livePids }

    $sorted = @($results | Sort-Object Started)
    # An unfiltered walk is the picture everybody else may reuse (-Cached).
    if (-not ($Brand -or $Here -or $Detached -or $Orphans -or $All -or $IncludeSystem)) { _ai-snapshot-write -Rows $sorted }
    return $sorted
}

function _ai-age-str {
    param([TimeSpan]$T)
    if ($T.TotalDays -ge 1) { return ('{0}d{1:00}h' -f [int]$T.TotalDays, $T.Hours) }
    if ($T.TotalHours -ge 1) { return ('{0}h{1:00}m' -f [int]$T.TotalHours, $T.Minutes) }
    if ($T.TotalMinutes -ge 1) { return ('{0}m{1:00}s' -f [int]$T.TotalMinutes, $T.Seconds) }
    return ('{0}s' -f [int]$T.TotalSeconds)
}

# ---------------------------------------------------------------------------
# Display
# ---------------------------------------------------------------------------

function Show-AiAgent {
    <#
    .SYNOPSIS
      AI agents grouped by owning tab: this tab first, then every other tab,
      then agents no terminal owns.
    .PARAMETER Here
      Only this tab's group.
    .PARAMETER All
      Include helpers and the shells/tools agents spawned.
    .PARAMETER Detached
      Only agents no terminal owns.
    .PARAMETER IncludeSystem
      Include processes matching the system-process filter; off by default.
    .PARAMETER Orphans
      Show agents whose parent process has exited; off by default.
    .PARAMETER Quiet
      Suppress the message shown when no agents are found; off by default.
    .PARAMETER HighlightPid
      Process IDs to mark as NEW in the display; defaults to an empty list.
    .PARAMETER InputObject
      Agent objects to display instead of retrieving a fresh agent list; defaults to none.
    #>
    [CmdletBinding()]
    param(
        [string[]]$Brand,
        [switch]$All,
        [switch]$IncludeSystem,
        [switch]$Here,
        [switch]$Detached,
        [switch]$Orphans,
        [switch]$Quiet,
        [int[]]$HighlightPid = @(),
        [object[]]$InputObject
    )

    $agents = if ($PSBoundParameters.ContainsKey('InputObject')) { @($InputObject) }
              else { @(Get-AiAgent -Brand $Brand -All:$All -IncludeSystem:$IncludeSystem -Here:$Here -Detached:$Detached -Orphans:$Orphans) }

    if (-not $agents) {
        if (-not $Quiet) { Write-Host 'No AI agents running.' -ForegroundColor DarkGray }
        return
    }

    $byPidIdx = @{}
    foreach ($a in $agents) { $byPidIdx[$a.Pid] = $a }

    # Group key: orphans get their own group; otherwise the owning tab, or -
    # for detached work - who launched it, so "no terminal" is itself
    # categorised by scheduled task / orchestrator.
    $groups = @{}
    foreach ($a in $agents) {
        $key = if ($a.Orphan) { 'orphans' } elseif ($a.TabPid) { "tab:$($a.TabPid)" } else { "none:$($a.For)" }
        if (-not $groups.ContainsKey($key)) { $groups[$key] = [System.Collections.Generic.List[object]]::new() }
        $groups[$key].Add($a)
    }

    # This tab first, other tabs by name, no-terminal last.
    $ordered = @()
    $mine = $groups.Keys | Where-Object { $_ -ne 'orphans' -and $groups[$_][0].IsMyTab } | Select-Object -First 1
    if ($mine) { $ordered += $mine }
    if ($groups.ContainsKey('orphans')) { $ordered += 'orphans' }   # right after your own tab: these want eyes
    $ordered += ($groups.Keys |
        Where-Object { $_ -ne $mine -and $_ -ne 'orphans' -and $_ -notlike 'none:*' } |
        Sort-Object { $groups[$_][0].TabName })
    $ordered += ($groups.Keys | Where-Object { $_ -like 'none:*' } | Sort-Object)

    $total = @($agents | Where-Object Kind -eq 'agent').Count
    Write-Host ''
    Write-Host ("  $total AI agent" + $(if ($total -ne 1) { 's' } else { '' }) + " in $($ordered.Count) group" + $(if ($ordered.Count -ne 1) { 's' } else { '' })) -ForegroundColor White
    Write-Host ''

    foreach ($key in $ordered) {
        $members = $groups[$key]
        $first = $members[0]

        if ($key -eq 'orphans') {
            Write-Host '  ! ' -ForegroundColor Red -NoNewline
            Write-Host 'orphans' -ForegroundColor Red -NoNewline
            Write-Host "  parent process gone - $($members.Count) still running. Get-AiAgent -Orphans | Stop-AiAgent -WhatIf" -ForegroundColor DarkGray
        } elseif ($key -like 'none:*') {
            Write-Host '  - ' -ForegroundColor DarkGray -NoNewline
            Write-Host $first.For -ForegroundColor Yellow -NoNewline
            Write-Host '  (no terminal)' -ForegroundColor DarkGray
        } else {
            $isMine = $first.IsMyTab
            $named = ($first.TabName -ne "pwsh $($first.TabPid)")
            Write-Host ($isMine ? '  > ' : '  - ') -ForegroundColor DarkGray -NoNewline
            Write-Host $first.TabName -ForegroundColor ($isMine ? 'Green' : 'White') -NoNewline
            if ($isMine) { Write-Host '  (this tab)' -ForegroundColor DarkGreen -NoNewline }
            if ($named) { Write-Host ("  pwsh $($first.TabPid)") -ForegroundColor DarkGray } else { Write-Host '' }
            if (-not $named -and -not $isMine) {
                Write-Host '      (unnamed - run  tabname <name>  in that tab)' -ForegroundColor DarkGray
            }
        }

        # Roots of this group, then their children beneath them.
        $inGroup = @{}
        foreach ($m in $members) { $inGroup[$m.Pid] = $true }
        $rendered = @{}

        $emit = {
            param($a, [int]$depth)
            if ($rendered.ContainsKey($a.Pid)) { return }
            $rendered[$a.Pid] = $true

            $pad = '      ' + ('  ' * $depth)
            $color = if ($a.Color) { $a.Color } else { 'White' }
            Write-Host $pad -NoNewline
            if ($depth -gt 0) { Write-Host '`- ' -ForegroundColor DarkGray -NoNewline }
            Write-Host ('{0,-8}' -f $a.Brand) -ForegroundColor $color -NoNewline
            Write-Host ('{0,-7}' -f $a.Pid) -ForegroundColor Gray -NoNewline
            Write-Host ('{0,-20} ' -f $(if ($a.Model) { $a.Model } else { '-' })) -ForegroundColor White -NoNewline
            $oc = switch ($a.Origin) { 'tty' { 'DarkGray' } 'headless' { 'Yellow' } default { 'Red' } }
            Write-Host ('{0,-9}' -f $a.Origin) -ForegroundColor $oc -NoNewline
            Write-Host ('{0,7}' -f (_ai-age-str $a.Age)) -ForegroundColor DarkGray -NoNewline
            Write-Host ('{0,8}MB' -f $a.MemMB) -ForegroundColor DarkGray -NoNewline
            if ($a.Kind -ne 'agent') { Write-Host "  $($a.Kind)" -ForegroundColor DarkGray -NoNewline }
            if ($a.IsSelfChain) { Write-Host '  <- this session' -ForegroundColor DarkGreen -NoNewline }
            if ($a.Orphan) { Write-Host '  ORPHAN' -ForegroundColor White -BackgroundColor DarkRed -NoNewline }
            if ($a.Pid -in $HighlightPid) { Write-Host '  NEW' -ForegroundColor Black -BackgroundColor Green -NoNewline }
            Write-Host ''

            $detail = '        ' + ('  ' * $depth)
            # Say who the parent is whenever indentation cannot: the parent agent
            # is in another group, or the parent process is gone.
            if ($a.Orphan) {
                $was = if ($a.OrphanOf) { "was child of $($a.OrphanOf)" } else { "parent pid $($a.ParentPid) has exited" }
                $where = if ($a.For) { " - worked for '$($a.For)'" } else { '' }
                Write-Host ($detail + $was + $where) -ForegroundColor Red
            } elseif ($a.Under -and -not $inGroup.ContainsKey($a.Under.Pid)) {
                Write-Host ($detail + "child of $($a.Under.Brand) $($a.Under.Pid)") -ForegroundColor DarkGray
            }
            if ($a.Via) { Write-Host ($detail + "via $($a.Via)") -ForegroundColor DarkYellow }
            if ($a.Task) {
                $t = if ($a.Task.Length -gt 88) { $a.Task.Substring(0, 88) + '...' } else { $a.Task }
                Write-Host ($detail + 'task: ' + $t) -ForegroundColor DarkGray
            }
            if (-not $All -and $a.Kind -eq 'agent' -and $a.Descendants -gt 0) {
                $noun = if ($a.Descendants -eq 1) { 'child process' } else { 'child processes' }
                Write-Host ($detail + "+$($a.Descendants) $noun") -ForegroundColor DarkGray
            }

            foreach ($c in @($members | Where-Object { $_.Under -and $_.Under.Pid -eq $a.Pid } | Sort-Object Started)) {
                & $emit $c ($depth + 1)
            }
        }

        $roots = if ($key -eq 'orphans') { @($members) } else { @($members | Where-Object { -not $_.Under -or -not $inGroup.ContainsKey($_.Under.Pid) }) }
        foreach ($r in ($roots | Sort-Object Started)) { & $emit $r 0 }
        Write-Host ''
    }
}

function Watch-AiAgent {
    <#
    .SYNOPSIS
      Live grouped view. Agents that appear while watching are flagged NEW.
    .PARAMETER Interval
      Seconds between refreshes; defaults to 3 seconds.
    .PARAMETER Brand
      Limit the view to agents matching these brand names; defaults to all brands.
    .PARAMETER All
      Include helpers and the shells/tools agents spawned; off by default.
    .PARAMETER Here
      Show only this tab's group; off by default.
    .PARAMETER Detached
      Show only agents no terminal owns; off by default.
    #>
    [CmdletBinding()]
    param([int]$Interval = 3, [string[]]$Brand, [switch]$All, [switch]$Here, [switch]$Detached)
    $known = @{}
    $first = $true
    try {
        while ($true) {
            $cur = @(Get-AiAgent -Brand $Brand -All:$All -Here:$Here -Detached:$Detached)
            $new = @(); $live = @{}
            foreach ($a in $cur) {
                $live[$a.Pid] = $true
                if (-not $known.ContainsKey($a.Pid) -and -not $first) { $new += $a.Pid }
            }
            $known = $live
            try { Clear-Host } catch { }
            Write-Host ("  watching AI agents - refresh ${Interval}s - Ctrl+C to stop   $(Get-Date -Format 'HH:mm:ss')") -ForegroundColor DarkGray
            Show-AiAgent -All:$All -Here:$Here -Detached:$Detached -HighlightPid $new -InputObject $cur
            $first = $false
            Start-Sleep -Seconds $Interval
        }
    } finally { Write-Host 'stopped watching.' -ForegroundColor DarkGray }
}

function Stop-AiAgent {
    <#
    .SYNOPSIS
      Stop an AI agent process and its children, with guards.
    .DESCRIPTION
      Refuses anything not currently classified as an AI agent, and anything in
      this shell's own ancestry. Children go first so nothing is orphaned.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        # Agents expose Pid; the alias makes `Get-AiAgent -Orphans | Stop-AiAgent` bind.
        [Parameter(ValueFromPipelineByPropertyName)][Alias('ProcessId', 'Pid')][int[]]$Id,
        [switch]$Tree,
        # Every agent whose parent process has exited. Confirms each one.
        [switch]$Orphans
    )
    begin {
        $known = @(Get-AiAgent -All -NoCache)
        $protect = Get-AiProtectedPid
        # Pipeline input is not bound yet in begin{}: collect, decide in end{}.
        $targets = [System.Collections.Generic.List[int]]::new()
        # -Orphans considers only this user's processes; another user's orphan is not ours to reap.
        if ($Orphans) { foreach ($o in @($known | Where-Object { $_.Orphan -and $_.Kind -eq 'agent' })) { if (_ai-owner-is-me $o.Pid) { $targets.Add([int]$o.Pid) } } }
    }
    process {
        foreach ($i in @($Id)) { if ($i -and -not $targets.Contains([int]$i)) { $targets.Add([int]$i) } }
    }
    end {
        if ($targets.Count -eq 0) {
            if ($Orphans) { Write-Host 'no orphans.' -ForegroundColor DarkGray; return }
            if ($MyInvocation.ExpectingInput) { Write-Host 'nothing to stop.' -ForegroundColor DarkGray; return }
            throw 'Stop-AiAgent: give -Id, pipe agents in, or use -Orphans.'
        }
        foreach ($target in $targets) {
            $a = $known | Where-Object Pid -eq $target | Select-Object -First 1
            if (-not $a) { Write-Error "pid $target is not a known AI agent process; refusing."; continue }
            if ($a.IsSelfChain) { Write-Error "pid $target is in this session's own ancestry; refusing."; continue }
            # Never let one agent end another's active work. A session with a
            # live terminal tab is interactive and off limits, full stop; an
            # explicit protect-list entry is off limits too. Only detached /
            # headless / orphan agents get past here.
            if (Test-AiProtected -Agent $a -ProtectList $protect) {
                $why = if ($a.Origin -eq 'tty' -or $a.TabPid) { "it is an interactive session (tab '$($a.For)')" } else { 'it is on the protect list' }
                Write-Error "pid $target is protected - refusing to kill: $why. Close it from its own window, or Unprotect-AiSession -Pid $target first."
                continue
            }

            $victims = @()
            if ($Tree) { $victims += @($known | Where-Object { $_.Under -and $_.Under.Pid -eq $target -and -not (Test-AiProtected -Agent $_ -ProtectList $protect) } | Sort-Object Started -Descending) }
            $victims += $a
            foreach ($v in $victims) {
                $desc = "$($v.Brand) pid $($v.Pid) ($($v.Name), $(_ai-age-str $v.Age) old)"
                # Only processes this user owns, whatever the classification said.
                if (-not (_ai-owner-is-me $v.Pid)) { Write-Error "$desc is not owned by the current user; refusing."; continue }
                if ($PSCmdlet.ShouldProcess($desc, 'Stop process')) {
                    try {
                        # PID-reuse guard: re-read the process right before the kill
                        # and kill through that same object, only if it is still the
                        # process the snapshot saw (start time within 1 s).
                        $live = Get-Process -Id $v.Pid -ErrorAction SilentlyContinue
                        if (-not $live -or -not $v.Started -or [Math]::Abs(($live.StartTime - $v.Started).TotalSeconds) -gt 1) {
                            Write-Warning "$desc is gone or its pid was reused; skipped."
                            continue
                        }
                        $live.Kill()
                        if (-not $live.WaitForExit(300)) { Write-Warning "$desc still running." }
                        else { Write-Host "stopped $desc" -ForegroundColor DarkGray }
                    } catch { Write-Error "could not stop $desc - $($_.Exception.Message)" }
                }
            }
        }
    }
}

# Every process descended from a root, breadth-first. Used by the AI tab panel,
# where the rule is "if it came from this tab it is AI work" - no brand gate.
function Get-AiTabProcess {
    <#
    .SYNOPSIS
      Everything descended from a tab's shell, labelled by brand where known and
      shown plainly where not.
    .PARAMETER TabPid
      The shell that owns the tab. Defaults to this shell's tab.
    .PARAMETER IncludeNoise
      Include conhost.exe and openconsole.exe processes in the subtree; off by default.
    .PARAMETER ProcessIndex
      Reuse a process index with Map and Kids tables; defaults to building an index from the process snapshot.
    #>
    [CmdletBinding()]
    param([int]$TabPid = 0, [switch]$IncludeNoise, [hashtable]$ProcessIndex)

    $rules = _ai-rules-cached
    # Reuse the snapshot Get-AiAgent just took, if it is fresh enough.
    $procs = if ($script:AiLastProcs -and $script:AiLastProcsAt -and ((Get-Date) - $script:AiLastProcsAt).TotalSeconds -lt 4) { $script:AiLastProcs }
             else { Get-AiProcessSnapshot }
    $byPid = if($ProcessIndex){$ProcessIndex.Map}else{@{}}; $kids = if($ProcessIndex){$ProcessIndex.Kids}else{@{}}
    if(-not $ProcessIndex){foreach ($p in $procs) {
        $id = [int]$p.ProcessId
        $byPid[$id] = $p
        $up = [int]$p.ParentProcessId
        if (-not $kids.ContainsKey($up)) { $kids[$up] = [System.Collections.Generic.List[object]]::new() }
        $kids[$up].Add($p)
    }}
    if (-not $TabPid) {
        $anc = _ai-ancestors -Map $byPid -ProcessId $PID
        $t = _ai-tab-root -Map $byPid -Kids $kids -Ancestors $anc -Self $byPid[$PID]
        if (-not $t) { return @() }
        $TabPid = $t.Pid
    }

    $now = Get-Date
    $out = [System.Collections.Generic.List[object]]::new()
    $queue = [System.Collections.Generic.Queue[object]]::new()
    $queue.Enqueue(@{ Pid = $TabPid; Depth = 0 })
    $seen = @{ $TabPid = $true }

    while ($queue.Count -gt 0) {
        $node = $queue.Dequeue()
        $parentProc = $byPid[[int]$node.Pid]
        foreach ($c in @($kids[[int]$node.Pid])) {
            $id = [int]$c.ProcessId
            if ($seen.ContainsKey($id)) { continue }
            # Never descend into the kernel: a process that exited mid-enumeration
            # can come back with no pid, which reads as 0, and kids[0] is the
            # System tree (smss, Memory Compression, ...). Same for no start time.
            if ($id -le 4 -or -not $c.CreationDate) { continue }
            # A child cannot predate its parent: if it does, the parent pid was
            # reused after the real parent died, and this is not our subtree.
            if ($parentProc -and $parentProc.CreationDate -and $c.CreationDate -lt $parentProc.CreationDate) { continue }
            # Our own machinery is not the tab's work: the panel pane, and the
            # Claude status line (bash -> bash -> pwsh statusline\claude.ps1,
            # which otherwise reads as three "orchestrators" under every Claude).
            if ("$($c.CommandLine)" -match 'AIAgents[\\/](panes|statusline)[\\/]|AIAgents[\\/]bin[\\/](footer-feed|terminal-host)\.') { continue }
            $seen[$id] = $true
            $queue.Enqueue(@{ Pid = $id; Depth = $node.Depth + 1 })

            $name = "$($c.Name)"
            if (-not $IncludeNoise -and $name -match '^(conhost|openconsole)\.exe$') { continue }

            $cl = "$($c.CommandLine)"
            $hay = "$($c.ExecutablePath) $cl"
            $brand = $null; $color = 'Gray'; $isHelper = $false
            foreach ($r in $rules) {
                $hit = ($name -match $r.Exe) -or ($hay -match $r.Cmd)
                if ($hit -and $r.Brand -eq 'ai?' -and ($name -match $script:AiCarrierNames)) { $hit = $false }
                if (-not $hit) { continue }
                $brand = $r.Brand; $color = $r.Color
                $isHelper = [bool]($r.Helper -and "$name $cl" -match $r.Helper)
                break
            }

            # Unbranded is still shown - it came from this tab, so it is part of
            # the work. Label it with its script if it has one.
            $label = $brand
            if (-not $label) {
                $sm = [regex]::Match($cl, '([^\s"'']+\.(?:py|js|mjs|cjs|vbs|ts|rb|pl|ps1))')
                $label = if ($sm.Success) { Split-Path -Leaf $sm.Groups[1].Value } else { ($name -replace '\.exe$', '') }
            }

            $started = $c.CreationDate
            $model = if ($brand -and -not $isHelper) { _ai-model-of -Brand $brand -ProcessId $id -CommandLine $cl } else { $null }
            $out.Add([pscustomobject]@{
                Pid = $id; Depth = $node.Depth; ParentPid = [int]$c.ParentProcessId
                Brand = $brand; Label = $label; Color = $color
                Model = $model
                Orphan = $false     # a subtree walk only reaches live parents; orphans are found by Get-AiAgent
                IsHelper = $isHelper; Name = $name
                Age = if ($started) { $now - $started } else { [TimeSpan]::Zero }
                MemMB = [math]::Round(([double]$c.WorkingSetSize / 1MB), 0)
                Task = _ai-short-task $cl
                CommandLine = $cl
            })
        }
    }
    return $out
}

Set-Alias -Name agents  -Value Show-AiAgent  -Scope Global -Force
Set-Alias -Name agentsw -Value Watch-AiAgent -Scope Global -Force
Set-Alias -Name tabname -Value Set-AiTabName -Scope Global -Force

# Registering and protecting this shell used to happen HERE, on every import.
# That ran a full Win32_Process walk and two locked state writes in every tool
# shell, status-line render, job shell and usage runspace (the tmp-file litter
# and mutex contention in the state dir). It now happens once, in
# AIAgents.psm1, only for an interactive shell (see Test-AiSilent).
