#requires -Version 7.0
# ============================================================================
# aiagents - one command for scripts and AIs
# ============================================================================
# Everything the toolkit does, reachable from a single non-interactive call, so
# an AI (or a subagent, or a job) can drive it from its own shell without the
# interactive aliases. Silent by design: it prints data, never opens a window,
# unless a subcommand explicitly asks for a full-mode job.
#
#   pwsh -NoProfile -Command "Import-Module <toolkit>\AIAgents.psd1; aiagents timer 5m -Claude 'check the deploy'"
#
# Conventions:
#   -json          every verb that has it prints ONE JSON ARRAY (0 items -> [],
#                  1 item -> [x]) so a caller never has to special-case shapes
#   -flag value    a value that itself starts with '-' must be written as
#                  -flag=value; everything after a bare '--' is positional
#   unknown verb   prints the help summary and exits 1
#
# `aiagents help` is the human index; `aiagents capabilities` is the same index
# as JSON. Both come from ONE table (_ai-cli-manifest), so they cannot drift.
# ============================================================================

# The module root, even when $env:AIAGENTS_HOME is not set (cli.ps1 lives in src\).
$script:AiHome = Split-Path -Parent $PSScriptRoot

# Flags that never take a value. The parser needs to know, or `-repeat 5m`
# would swallow the delay as the value of -repeat.
$script:AiCliSwitches = @('json', 'all', 'here', 'detached', 'refresh', 'repeat', 'full', 'persist', 'diff', 'keep', 'whatif', 'passthru', 'nogroup', 'quiet')

# ---------------------------------------------------------------------------
# The one table: every verb, its group, usage, flags and an example. `help`
# renders it for humans, `capabilities` emits it as JSON, the completer reads
# the flags from it.
# ---------------------------------------------------------------------------
function _ai-cli-manifest {
    $ver = $null; try { $ver = (Import-PowerShellDataFile (Join-Path $script:AiHome 'AIAgents.psd1')).ModuleVersion } catch { }
    $c = @(
        # ---- See --------------------------------------------------------------
        [ordered]@{ group = 'See'; name = 'agents';  usage = 'agents [-here|-detached|-all] [-json]'; summary = 'List every AI agent, grouped by owning tab; your tab first, then detached/orphans.'; flags = @('-here (this tab only)', '-detached (no-terminal only)', '-all (include helpers/shells)', '-json'); example = 'aiagents agents -json' }
        [ordered]@{ group = 'See'; name = 'agentsw'; usage = 'agentsw'; summary = 'Live agent view in this pane (refreshes; new agents flagged NEW; Ctrl+C stops). Shell alias too.'; flags = @(); example = 'agentsw' }
        [ordered]@{ group = 'See'; name = 'usage';   usage = 'usage [-json] [-refresh]'; summary = 'Quota per provider, account and premium pool (every configured claude/codex account, plus premium pools such as gpt-reserve).'; flags = @('-json', '-refresh'); example = 'aiagents usage -json' }
        [ordered]@{ group = 'See'; name = 'tabs';    usage = 'tabs [-json]'; summary = 'Open terminal tabs: name, cwd, open since, and whether a transcript is being logged.'; flags = @('-json'); example = 'aiagents tabs' }
        [ordered]@{ group = 'See'; name = 'top';     usage = 'top [-count <n>] [-nogroup] [-json]'; summary = 'Busiest processes right now (1 s CPU sample + RAM), grouped by the tab that owns them. Any process, not only AI.'; flags = @('-count <n> (default 15)', '-nogroup', '-json'); example = 'aiagents top -count 10' }
        # ---- Name -------------------------------------------------------------
        [ordered]@{ group = 'Name'; name = 'tabname'; usage = 'tabname <name>'; summary = 'Name this terminal tab; the name becomes the group heading everywhere (agents, panel, status line). Shell alias too.'; flags = @('<name>'); example = 'aiagents tabname "B2 verification"' }
        # ---- Schedule ---------------------------------------------------------
     [ordered]@{ group = 'Schedule'; name = 'timer';  alias = 'aitimer';  usage = 'timer <in> (-Claude|-Codex|-OpenCode|-Command <text>) [-pid <live Codex PID> | -resume <session UUID>] [-submit enter|tab|auto] [-at <HH:mm>] [-repeat] [-name <n>]'; summary = 'Fire once or repeat silently. -Codex -pid writes text and a separate submit key to the exact live console without changing focus.'; flags = @('<in: 30s|5m|2h|1d>', '-Claude "..." | -Codex "..." | -OpenCode "..." | -Command "..."', '-pid <live Codex PID>', '-submit enter|tab|auto (auto needs -sessionid and -codexhome)', '-sessionid <live Codex session UUID>', '-resume <saved Claude or Codex session UUID>', '-codexhome <absolute Codex home>', '-at "HH:mm" | "tomorrow HH:mm"', '-repeat', '-maxruns <n>', '-full', '-name <n>', '-cwd <dir>', '-claudemodel <m>', '-codexmodel <m>', '-opencodemodel <m>', '-json'); example = 'aiagents timer 5m -Codex "Continue the task" -pid 4236 -submit auto -sessionid "<session-uuid>" -codexhome "%USERPROFILE%\.codex"' }
     [ordered]@{ group = 'Schedule'; name = 'cron';   alias = 'aicron';  usage = 'cron "<m h dom mon dow>" (-Claude|-Codex|-OpenCode|-Command <text>) [-pid <live Codex PID> | -resume <session UUID>] [-submit enter|tab|auto] [-name <n>]'; summary = 'Standard 5-field cron. -Codex -pid submits to a live console; auto reads that session state to choose Enter or Tab. -resume follows up a saved CLI session when it has no active writer.'; flags = @('"<m h dom mon dow>"', '-Claude|-Codex|-OpenCode|-Command "..."', '-pid <live Codex PID>', '-submit enter|tab|auto (auto needs -sessionid and -codexhome)', '-sessionid <live Codex session UUID>', '-resume <saved Claude or Codex session UUID>', '-codexhome <absolute Codex home>', '-maxruns <n>', '-full', '-name <n>', '-cwd <dir>', '-opencodemodel <m>', '-json'); example = 'aiagents cron "*/5 * * * *" -Codex "Continue the task; remove this job when done" -pid 4236 -submit auto -sessionid "<session-uuid>" -codexhome "%USERPROFILE%\.codex" -name "task-keepalive"' }
        [ordered]@{ group = 'Schedule'; name = 'jobs';   usage = 'jobs [-all] [-json]'; summary = 'List scheduled timers/cron jobs.'; flags = @('-all (include finished)', '-json'); example = 'aiagents jobs -json' }
        [ordered]@{ group = 'Schedule'; name = 'run';    usage = 'run <id> [-json]'; summary = 'Fire a scheduled job now.'; flags = @('<id>', '-json'); example = 'aiagents run deploy-check' }
        [ordered]@{ group = 'Schedule'; name = 'remove'; usage = 'remove <id>... | remove -all [-json]'; summary = 'Delete a job (or all).'; flags = @('<id>', '-all', '-json'); example = 'aiagents remove deploy-check' }
        [ordered]@{ group = 'Schedule'; name = 'log';    usage = 'log <id>'; summary = "A silent job's latest captured output."; flags = @('<id>'); example = 'aiagents log deploy-check' }
        [ordered]@{ group = 'Schedule'; name = 'scheduler'; usage = 'scheduler [start|stop|status|install|uninstall] [-json]'; summary = 'The background tick engine that runs due jobs. No subcommand: daemon status plus the job list.'; flags = @('start|stop|status|install|uninstall', '-json (with status or no subcommand)'); example = 'aiagents scheduler status' }
        [ordered]@{ group = 'Schedule'; name = 'remind'; usage = 'remind <in|HH:mm|"tomorrow HH:mm"> "<text>" [-json]'; summary = 'A silent reminder: at the time (or after the delay) the text is queued as a note; `aiagents notes` and the opt-in prompt hook show it. No toast, no window.'; flags = @('<in: 5m|2h> or <at: 09:30 | "tomorrow 07:00">', '"<text>"', '-name <n>', '-json'); example = 'aiagents remind 20m "stand up and stretch"' }
        [ordered]@{ group = 'Schedule'; name = 'notes';  usage = 'notes [-keep] [-json]'; summary = 'Print pending reminder notes and clear them (-keep to leave them queued).'; flags = @('-keep', '-json'); example = 'aiagents notes' }
        # ---- Shell ------------------------------------------------------------
        [ordered]@{ group = 'Shell'; name = 'status';  usage = 'status [-json]'; summary = 'Whether the toolkit is loaded here, how this shell is treated (silent / persisted), and whether the scheduler is running.'; flags = @('-json'); example = 'aiagents status' }
        [ordered]@{ group = 'Shell'; name = 'silent';  usage = 'silent on|off|status [-persist] [-json]'; summary = 'Toggle silent mode for THIS shell (process scope). -persist makes it the default for every new shell of this user.'; flags = @('on|off|status', '-persist', '-json'); example = 'aiagents silent on' }
        [ordered]@{ group = 'Shell'; name = 'transcript'; usage = 'transcript on|off|status [-json]'; summary = 'Log everything in this tab to %LOCALAPPDATA%\AIAgents\transcripts\<tab>-<stamp>.txt (Start-Transcript, append).'; flags = @('on|off|status', '-json'); example = 'aiagents transcript on' }
        [ordered]@{ group = 'Shell'; name = 'clean';   usage = 'clean [-whatif] [-json]'; summary = 'Remove stale toolkit state: dead-pid ident/panel entries, old .tmp files, old job logs, dead panel scripts, finished jobs older than 7 days. Never touches live entries.'; flags = @('-whatif', '-json'); example = 'aiagents clean -whatif' }
        [ordered]@{ group = 'Shell'; name = 'reap';    usage = 'reap [-json]'; summary = "Kill the toolkit's OWN stray processes (leftover panel panes, a scheduler daemon still up with no jobs) and orphaned agent helpers (a tool such as Codex's rg.exe whose launcher and owning agent have both exited; exact PID + start time). Safe and fast - run it often. Never touches your shells, interactive tabs, shells hosting a live AI, or anything tagged keepalive/reap-protect."; flags = @('-json'); example = 'aiagents reap' }
        [ordered]@{ group = 'Shell'; name = 'watch';   usage = 'watch <every> [-diff] "<command>"'; summary = 'Re-run a command in this pane every interval; -diff prints only when its output changed. In-process, Ctrl+C stops. Shell alias: watch { ... }.'; flags = @('<every: 2s|30s|5m>', '-diff', '"<command>"'); example = 'aiagents watch 5s -diff "git status --short"' }
        [ordered]@{ group = 'Shell'; name = 'capabilities'; usage = 'capabilities'; summary = 'This manifest as JSON (for AIs).'; flags = @(); example = 'aiagents capabilities' }
        [ordered]@{ group = 'Shell'; name = 'help';    usage = 'help [command]'; summary = 'Grouped human help; with a command, its usage, flags and example.'; flags = @('[command]'); example = 'aiagents help timer' }
        # ---- Visible (interactive only) ----------------------------------------
        [ordered]@{ group = 'Visible'; name = 'aitab';  usage = 'aitab [name] [-Launch <cmd>]'; summary = 'Open a new AI-shell tab with its own agent panel. Opens UI - interactive only, not a CLI verb.'; flags = @(); example = 'aitab "nightly build"'; interactive = $true }
        [ordered]@{ group = 'Visible'; name = 'panels'; usage = 'panels'; summary = 'Open an agent panel on every terminal tab. Opens UI - interactive only, not a CLI verb.'; flags = @(); example = 'panels'; interactive = $true }
        [ordered]@{ group = 'Visible'; name = 'aipwsh'; usage = 'aipwsh [name]'; summary = 'Open a new "AI PowerShell" tab (the fork). Opens UI - interactive only; refuses in silent mode.'; flags = @(); example = 'aipwsh'; interactive = $true }
    )
    [ordered]@{
        tool        = 'AIAgents'
        version     = "$ver"
        purpose     = 'Cross-brand visibility and control of AI agent processes on this Windows machine: list every running AI agent (any brand, any tab, and detached ones no terminal owns), read quota per account and premium pool, schedule timers/cron/reminders that fire any AI or command, and a few general shell tools (top, tabs, watch, transcript, clean) - all without opening a window when an AI is the caller.'
        entrypoint  = 'aiagents <command> [flags]'
        invoke_from_any_shell = "pwsh -NoProfile -Command `"Import-Module $(Join-Path (Split-Path -Parent $PSScriptRoot) 'AIAgents.psd1') -DisableNameChecking; aiagents <command>`"   # import by path first; the AI PowerShell fork tab imports it for you"
        machine_output = '-json always prints ONE JSON ARRAY (0 items -> [], 1 item -> [x]) on: agents, usage, tabs, top, jobs, timer, cron, remind, notes, run, remove, status, scheduler, silent, transcript, clean.'
        flag_syntax = 'Flags are case-insensitive: -flag value, -flag (switch), -flag=value (use this when the value starts with "-"), and everything after a bare -- is positional.'
        exit_codes  = 'Unknown command or a failed verb throws (exit code 1 under pwsh -Command); success is 0.'
        silent      = 'Auto-silent when stdio is redirected, the shell is non-interactive, an AI tool shell is anywhere above, or $env:AIAGENTS_SILENT is set: it prints data and never opens a window, splits a pane, or steals focus. The Visible group (aitab, panels, aipwsh) is for a human at a keyboard and is not reachable from this command.'
        commands    = $c
        safety = 'Read-only by default. It never changes how any CLI launches and never kills a working session: Stop-AiAgent refuses non-agents and this shell own ancestry, and protected sessions are honoured.'
        reap_what_you_start = 'Clean up everything you launch, FREQUENTLY - the moment it is no longer needed, and again before you finish. Reap all of these (yours and your descendants): (1) child processes and shells you spawn - pwsh/python/node/build/test/search runs; (2) agents and sub-agents you launch, and anything THEY spawned; (3) background jobs, watchers, daemons, servers, file tailers, long polls; (4) scheduled timers/cron you created - aiagents remove <id>; (5) panes, tabs, temporary sessions; (6) orphans - anything whose parent has exited, including work you abandoned. Run `aiagents reap` often: it clears the toolkit own strays (leftover panes, a jobless daemon, orphan console hosts) and is safe to run repeatedly. Verify a process is actually finished first (elapsed time alone is not proof). Never kill a working session, an interactive shell, or a live AI; a helper that MUST outlive your turn carries the literal token keepalive or reap-protect so the reaper spares it. These rules apply identically in an elevated (admin) AI PowerShell (same fork, module, files). One difference: Windows blocks a non-admin process from killing an elevated one, so a non-admin `aiagents reap` cannot clear an elevated stray - it returns those as blocked_need_elevation; run `aiagents reap` from an elevated AI PowerShell to clear them.'
        use_your_own_tools = 'Optional, not mandatory. If your own runtime has a better-suited built-in tool for a task - your native scheduling/cron, your own subagent list, etc. - use it; this toolkit does not require or restrict you. It exists for cross-brand visibility and for shells that lack such tools. Pick whatever works best.'
    }
}

function _ai-cli-help {
    param([string]$Topic)
    $m = _ai-cli-manifest
    if ($Topic) {
        $t = $Topic.ToLower()
        $e = $m.commands | Where-Object { $_.name -eq $t -or $_.alias -eq $t } | Select-Object -First 1
        if (-not $e) { Write-Host "no such command '$Topic'. run 'aiagents help'." -ForegroundColor Yellow; return }
        Write-Host ''
        Write-Host ("  aiagents {0}" -f $e.usage) -ForegroundColor White
        if ($e.alias) { Write-Host ("  shell alias: {0}" -f $e.alias) -ForegroundColor DarkGray }
        Write-Host ("  {0}" -f $e.summary) -ForegroundColor Gray
        if ($e.interactive) { Write-Host '  opens UI, interactive only' -ForegroundColor Yellow }
        if ($e.flags.Count) { Write-Host '  flags:' -ForegroundColor DarkGray; foreach ($f in $e.flags) { Write-Host ("    {0}" -f $f) -ForegroundColor DarkGray } }
        Write-Host ("  e.g.  {0}" -f $e.example) -ForegroundColor DarkCyan
        Write-Host ''
        return
    }
    Write-Host ''
    Write-Host ("  AI PowerShell {0}  -  aiagents <command> [flags]     (aiagents help <command> for details, -json for machine output)" -f $m.version) -ForegroundColor White
    foreach ($g in 'See', 'Name', 'Schedule', 'Shell', 'Visible') {
        $rows = @($m.commands | Where-Object group -eq $g)
        if (-not $rows) { continue }
        Write-Host ''
        Write-Host ("  {0}{1}" -f $g, $(if ($g -eq 'Visible') { '   (opens UI, interactive only)' } else { '' })) -ForegroundColor Cyan
        foreach ($e in $rows) {
            $summary = $e.summary
            if ($summary.Length -gt 78) { $summary = $summary.Substring(0, 75).TrimEnd() + '...' }
            Write-Host ("    {0,-14}" -f $e.name) -ForegroundColor White -NoNewline
            Write-Host $summary -ForegroundColor Gray
            Write-Host ("    {0,-14}e.g. {1}" -f '', $e.example) -ForegroundColor DarkGray
        }
    }
    Write-Host ''
}

# Every -json goes through here: one array, always, however many items.
function _ai-cli-json {
    param($Items, [int]$Depth = 6)
    $arr = @($Items | Where-Object { $null -ne $_ })
    if ($arr.Count -eq 0) { return '[]' }
    # pipe, do not -InputObject: -InputObject @(x) -AsArray would nest as [[x]]
    return ($arr | ConvertTo-Json -AsArray -Depth $Depth)
}

# A job as the small {ok,id,name,next} record timer/cron/run/remove/remind print under -json.
function _ai-cli-jobrec {
    param([string]$Id, $Job, [bool]$Ok = $true)
    [pscustomobject]@{
        ok   = $Ok
        id   = $Id
        name = if ($Job) { $Job.Name } else { $null }
        next = if ($Job -and $Job.NextRun -and $Job.State -ne 'done') { $Job.NextRun } else { $null }
    }
}

function _ai-cli-need {
    param([string]$Fn, [string]$Verb)
    if (-not (Get-Command $Fn -ErrorAction SilentlyContinue)) { throw "aiagents ${Verb}: $Fn is not loaded (src\extras.ps1 missing from the module?)" }
}

function _ai-silent-persisted { [bool][Environment]::GetEnvironmentVariable('AIAGENTS_SILENT', 'User') }

function Invoke-AIAgents {
    <#
    .SYNOPSIS
      One command for scripts and AIs: everything the AIAgents toolkit does, from
      a single non-interactive call. Silent by design.
    .DESCRIPTION
      aiagents <command> [flags]

      See:      agents, agentsw, usage, tabs, top
      Name:     tabname
      Schedule: timer, cron, jobs, run, remove, log, scheduler, remind, notes
      Shell:    status, silent, transcript, clean, watch, capabilities, help
      Visible:  aitab, panels, aipwsh   (open UI; interactive aliases, not verbs)

      `aiagents help` prints the grouped index, `aiagents help <command>` the
      usage, flags and an example of one command, `aiagents capabilities` the
      same as JSON. Add -json to any listing verb for ONE JSON ARRAY (0 items ->
      [], 1 item -> [x]). Write -flag=value when a value starts with '-'; after a
      bare -- everything is positional. An unknown command prints the index and
      throws (exit code 1 under pwsh -Command).
    .PARAMETER Args
      The command and its flags, as typed: aiagents timer 5m -Claude "check the deploy".
    .EXAMPLE
      aiagents agents -json
      Every running AI agent (any brand, any tab), as a JSON array.
    .EXAMPLE
      aiagents timer 1h -Claude "summarise new commits"
      Fire Claude once, silently, in an hour.
    .EXAMPLE
      aiagents remind 20m "stand up"
      A silent reminder: shows in `aiagents notes` (and at the prompt when Enable-AiPromptNotes is on).
    .EXAMPLE
      aiagents help scheduler
      Usage, flags and an example for one command.
    #>
    [CmdletBinding()]
    param([Parameter(ValueFromRemainingArguments)][string[]]$Args)

    if (-not $Args -or $Args.Count -eq 0) { _ai-cli-help; return }

    $cmd = "$($Args[0])".ToLower()
    $rest = @($Args | Select-Object -Skip 1)

    # Flag parser: -flag value, -flag (switch), -flag=value, and a bare -- after
    # which everything is positional. Known switches never take a value, and a
    # next token that is itself a flag is never taken as a value; a value that
    # must start with '-' (a negative number, a prompt beginning with a dash)
    # is written -flag=value.
    $named = @{}; $switches = @{}; $pos = @()
    $literal = $false
    for ($i = 0; $i -lt $rest.Count; $i++) {
        $t = "$($rest[$i])"
        if ($literal) { $pos += $t; continue }
        if ($t -eq '--') { $literal = $true; continue }
        if ($t -match '^-{1,2}([A-Za-z][\w-]*)=(.*)$') { $named[$Matches[1].ToLower()] = $Matches[2]; continue }
        if ($t -match '^-{1,2}[A-Za-z][\w-]*$') {
            $key = $t.TrimStart('-').ToLower()
            $next = if ($i + 1 -lt $rest.Count) { "$($rest[$i + 1])" } else { $null }
            $nextIsFlag = ($null -eq $next) -or ($next -eq '--') -or ($next -match '^-{1,2}[A-Za-z]')
            if ($key -in $script:AiCliSwitches -or $nextIsFlag) { $switches[$key] = $true }
            else { $named[$key] = $next; $i++ }
        } else { $pos += $t }
    }
    function _p([string]$k) { if ($named.ContainsKey($k)) { $named[$k] } else { $null } }
    function _s([string]$k) {
        if ($switches.ContainsKey($k)) { return $true }
        if ($named.ContainsKey($k)) { return ("$($named[$k])" -match '^(1|true|yes|on)$') }
        return $false
    }
    $json = _s 'json'

    switch ($cmd) {
        'help' { _ai-cli-help -Topic $(if ($pos.Count) { $pos[0] } else { (_p 'topic') }) }
        'agents' {
            if ($json) {
                $a = Get-AiAgent -Here:(_s 'here') -Detached:(_s 'detached') -All:(_s 'all')
                _ai-cli-json ($a | Select-Object Pid, Brand, Model, Kind, Origin, For, Task, TabPid, TabName, IsMyTab, @{n='UnderPid';e={$_.Under.Pid}}, @{n='UnderBrand';e={$_.Under.Brand}}, Orphan, CpuSec, MemMB, @{n='AgeSec';e={[int]$_.Age.TotalSeconds}}) 4
            }
            else { Show-AiAgent -Here:(_s 'here') -Detached:(_s 'detached') -All:(_s 'all') }
        }
        'agentsw' { Watch-AiAgent }
        'usage' {
            # A one-shot query should not print an hours-old cache: probe codex
            # now if the shared cache is past its TTL (a few seconds, once).
            if (-not (_s 'refresh')) { try { Update-AiUsageIfStale -MaxAgeSec $script:AiUsageTtlSec } catch { } }
            if ($json) { _ai-cli-json (Get-AiUsageTable -Refresh:(_s 'refresh')) 4 }
            else { Show-AiUsage -Refresh:(_s 'refresh') }
        }
        'tabs' {
            _ai-cli-need 'Get-AiTabInfo' $cmd
            if ($json) { _ai-cli-json (Get-AiTabInfo) 4 } else { Show-AiTab }
        }
        'top' {
            _ai-cli-need 'Get-AiTop' $cmd
            $n = if (_p 'count') { [int](_p 'count') } elseif (_p 'n') { [int](_p 'n') } else { 15 }
            if ($json) { _ai-cli-json (Get-AiTop -Count $n -NoGroup:(_s 'nogroup')) 4 } else { Show-AiTop -Count $n -NoGroup:(_s 'nogroup') }
        }
        'tabname' {
            $n = (@($pos) + @(_p 'name') | Where-Object { $_ }) -join ' '
            if ($n) { Set-AiTabName $n } else { Set-AiTabName }
        }
        'timer' {
            $in = if ($pos.Count) { $pos[0] } else { (_p 'in') }
            $at = _p 'at'
            if (-not $in -and -not $at) { throw 'timer needs a delay (aiagents timer 5m -Claude "...") or -at HH:mm' }
            $tp = @{
                Command = (_p 'command'); Claude = (_p 'claude'); Codex = (_p 'codex'); OpenCode = (_s 'opencode')
                Resume = (_p 'resume'); ClaudeModel = (_p 'claudemodel'); CodexModel = (_p 'codexmodel'); OpenCodeModel = (_s 'opencodemodel'); CodexHome = (_p 'codexhome'); TargetPid = [int](_p 'pid'); Submit = $(if (_p 'submit') { _p 'submit' } else { 'enter' }); SessionId = (_p 'sessionid')
                Repeat = (_s 'repeat'); Full = (_s 'full'); Name = (_p 'name'); Cwd = (_p 'cwd')
            }
            $tparams = (Get-Command New-AiTimer).Parameters
            if ($in) { $tp.In = $in }
            if ($at) { if ($tparams.ContainsKey('At')) { $tp.At = $at } else { throw 'this build of New-AiTimer has no -At yet; give a delay instead' } }
            if ((_p 'maxruns') -and $tparams.ContainsKey('MaxRuns')) { $tp.MaxRuns = [int](_p 'maxruns') }
            $id = New-AiTimer @tp
            if ($json) { _ai-cli-json (_ai-cli-jobrec -Id $id -Job (_ai-job-load $id)) } else { $id }
        }
        'cron' {
            $expr = if ($pos.Count) { $pos[0] } else { (_p 'expr') }
            if (-not $expr) { throw 'cron needs an expression, e.g. aiagents cron "0 9 * * 1-5" -Claude "..."' }
            $cp = @{
                Cron = $expr; Command = (_p 'command'); Claude = (_p 'claude'); Codex = (_p 'codex'); OpenCode = (_s 'opencode')
                Resume = (_p 'resume'); ClaudeModel = (_p 'claudemodel'); CodexModel = (_p 'codexmodel'); OpenCodeModel = (_s 'opencodemodel'); CodexHome = (_p 'codexhome'); TargetPid = [int](_p 'pid'); Submit = $(if (_p 'submit') { _p 'submit' } else { 'enter' }); SessionId = (_p 'sessionid')
                Full = (_s 'full'); Name = (_p 'name'); Cwd = (_p 'cwd')
            }
            if ((_p 'maxruns') -and (Get-Command New-AiCron).Parameters.ContainsKey('MaxRuns')) { $cp.MaxRuns = [int](_p 'maxruns') }
            $id = New-AiCron @cp
            if ($json) { _ai-cli-json (_ai-cli-jobrec -Id $id -Job (_ai-job-load $id)) } else { $id }
        }
        'jobs' {
            if ($json) { _ai-cli-json (Get-AiJob -IncludeDone:(_s 'all')) 6 }
            else { Show-AiJob -All:(_s 'all') }
        }
        'run' {
            $id = if ($pos.Count) { $pos[0] } else { (_p 'id') }
            if (-not $id) { throw 'run needs a job id: aiagents run <id>' }
            $j = _ai-job-load $id
            if ($j) {
                Invoke-AiJob -Job $j
                if ($json) { _ai-cli-json (_ai-cli-jobrec -Id $id -Job $j) }
                elseif (-not (Test-AiSilent)) { Write-Host "fired $id" -ForegroundColor DarkGray }
            } else {
                if ($json) { _ai-cli-json (_ai-cli-jobrec -Id $id -Job $null -Ok $false) } else { Write-Output "no job $id" }
            }
        }
        'remove' {
            $ids = if (_s 'all') { @(Get-AiJob -IncludeDone | ForEach-Object { $_.Id }) } else { @(@($pos) + @(_p 'id') | Where-Object { $_ }) }
            if (-not $ids.Count -and -not (_s 'all')) { throw 'remove needs a job id (or -all): aiagents remove <id>' }
            $recs = foreach ($id in $ids) {
                $j = _ai-job-load $id
                if ($j) { Remove-AiJob -Id $id -Confirm:$false; _ai-cli-jobrec -Id $id -Job ([pscustomobject]@{ Name = $j.Name; NextRun = $null }) }
                else { _ai-cli-jobrec -Id $id -Job $null -Ok $false; if (-not $json -and -not (Test-AiSilent)) { Write-Host "no job $id" -ForegroundColor DarkGray } }
            }
            if ($json) { _ai-cli-json $recs }
        }
        'log' {
            $id = if ($pos.Count) { $pos[0] } else { (_p 'id') }
            if (-not $id) { throw 'log needs a job id: aiagents log <id>' }
            $latest = Get-ChildItem -LiteralPath $script:AiJobLogDir -Filter "$id-*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($latest) { Get-Content -LiteralPath $latest.FullName } else { Write-Output "no log for $id yet" }
        }
        'scheduler' {
            $sub = if ($pos.Count) { $pos[0].ToLower() } else { '' }
            $running = Test-AiSchedulerRunning
            switch ($sub) {
                ''          {
                    # Daemon status and the job list together (the `scheduler`
                    # shell alias shows the same thing).
                    if ($json) { _ai-cli-json ([pscustomobject]@{ running = $running; jobs = @(Get-AiJob -IncludeDone:(_s 'all')) }) 6 }
                    else { Show-AiJob -All:(_s 'all') }
                }
                'start'     {
                    $ok = [bool](Start-AiScheduler)
                    if ($json) { _ai-cli-json ([pscustomobject]@{ ok = $ok; running = [bool](Test-AiSchedulerRunning) }) }
                    else { Write-Output $(if ($ok) { 'scheduler running' } else { 'scheduler failed to start' }) }
                }
                'stop'      { Stop-AiScheduler; if ($json) { _ai-cli-json ([pscustomobject]@{ ok = $true; running = [bool](Test-AiSchedulerRunning) }) } }
                'status'    {
                    if ($json) { _ai-cli-json ([pscustomobject]@{ running = $running; jobs = @(Get-AiJob).Count }) }
                    else { Write-Output ("scheduler: " + $(if ($running) { 'running' } else { 'not running' })) }
                }
                'install'   { Register-AiSchedulerAtLogon | Out-Null; Start-AiScheduler | Out-Null }
                'uninstall' { Unregister-AiSchedulerAtLogon }
                default     { throw "scheduler: unknown subcommand '$sub' (start|stop|status|install|uninstall)" }
            }
        }
        'status' {
            $s = Test-AiAgents
            $running = Test-AiSchedulerRunning
            if ($json) {
                _ai-cli-json ([pscustomobject]@{
                    version = "$($s.Version)"; loaded = $s.Loaded; home = $s.Home; aiTab = $s.AiTab
                    silent = $s.Silent; silentPersisted = $s.SilentPersisted; panel = $s.Panel; scheduler = $running
                    shellPid = $PID
                })
            } else {
                "AIAgents $($s.Version)  loaded=$($s.Loaded)  home=$($s.Home)"
                "  this shell: " + $(if ($s.AiTab) { 'AI PowerShell tab (auto-panel on)' } else { 'normal tab (commands available; no auto-panel)' })
                "  silent: " + $(if ($s.SilentPersisted) { 'yes (persisted for every new shell; aiagents silent off -persist)' } elseif ($s.Silent) { 'yes' } else { 'no' }) + "   scheduler: " + $(if ($running) { 'running' } else { 'idle' })
            }
        }
        { $_ -in 'capabilities', 'caps' } { _ai-cli-manifest | ConvertTo-Json -Depth 6 }
        'reap' {
            # Reap what the toolkit started (stray panes, a jobless daemon, orphan
            # console hosts) - safe to run often. Never touches your shells or live
            # AI sessions. A stray it could not kill is almost always ELEVATED: a
            # non-admin shell cannot end an admin process, so run `aiagents reap`
            # from an elevated AI PowerShell to clear those.
            $r = @(Invoke-AiReap)
            $blocked = @($script:AiReapBlocked)
            $stuck = @($script:AiReapStuck)
            $unverifiedPanels = @($script:AiReapUnverifiedPanels)
            if (Test-AiSilent) {
                [pscustomobject]@{ reaped = $r; blocked_need_elevation = $blocked; unkillable = $stuck; unverified_panels = $unverifiedPanels } | ConvertTo-Json -Compress
            }
            else {
                if ($r.Count) { Write-Host ("reaped {0} toolkit stray(s): {1}" -f $r.Count, ($r -join ', ')) -ForegroundColor DarkGray }
                elseif (-not $blocked.Count -and -not $stuck.Count -and -not $unverifiedPanels.Count) { Write-Host 'nothing to reap - clean.' -ForegroundColor DarkGray }
                if ($unverifiedPanels.Count) {
                    Write-Host ("  Left panels with unverified launch identity running: {0}" -f ($unverifiedPanels -join ', ')) -ForegroundColor Yellow
                }
                if ($stuck.Count) { Write-Host ("  {0} process(es) are UNKILLABLE, stuck exiting in the kernel; no one can end them, only a reboot clears them: {1}" -f $stuck.Count, ($stuck -join ', ')) -ForegroundColor Red }
                if ($blocked.Count) { Write-Host ("  {0} stray(s) are ELEVATED and could not be reaped from this non-admin shell ({1}) - run 'aiagents reap' from an elevated AI PowerShell." -f $blocked.Count, ($blocked -join ', ')) -ForegroundColor Yellow }
            }
        }
        'where' { Test-AiAgents | Format-List | Out-String }
        'silent' {
            $sub = if ($pos.Count) { $pos[0].ToLower() } else { 'status' }
            $persist = _s 'persist'
            switch ($sub) {
                'on' {
                    # Process scope by default: silences THIS shell and what it
                    # starts. -persist writes the user env var too, which makes
                    # every future shell of this user silent (the old behaviour).
                    $env:AIAGENTS_SILENT = '1'
                    if ($persist) { [Environment]::SetEnvironmentVariable('AIAGENTS_SILENT', '1', 'User') }
                    if ($json) { _ai-cli-json ([pscustomobject]@{ silent = $true; scope = $(if ($persist) { 'user' } else { 'process' }); persisted = (_ai-silent-persisted) }) }
                    else { Write-Output $(if ($persist) { 'silent mode ON for this shell and every new shell (persisted)' } else { 'silent mode ON for this shell (add -persist for every new shell)' }) }
                }
                'off' {
                    $env:AIAGENTS_SILENT = $null
                    if ($persist) { [Environment]::SetEnvironmentVariable('AIAGENTS_SILENT', $null, 'User') }
                    $still = _ai-silent-persisted
                    if ($json) { _ai-cli-json ([pscustomobject]@{ silent = [bool](Test-AiSilent); scope = $(if ($persist) { 'user' } else { 'process' }); persisted = $still }) }
                    else {
                        Write-Output 'silent mode OFF for this shell'
                        if ($still) { Write-Output '  (still persisted for new shells: aiagents silent off -persist clears that)' }
                        elseif (Test-AiSilent) { Write-Output '  (this shell is still auto-silent: redirected stdio, non-interactive, or under an AI tool shell)' }
                    }
                }
                'status' {
                    $now = [bool](Test-AiSilent); $per = _ai-silent-persisted
                    if ($json) { _ai-cli-json ([pscustomobject]@{ silent = $now; persisted = $per; env = [bool]$env:AIAGENTS_SILENT }) }
                    else { Write-Output ("silent: " + $(if ($now) { 'yes' } else { 'no' }) + $(if ($per) { ' (persisted)' } else { '' })) }
                }
                default  { throw "silent: unknown subcommand '$sub' (on|off|status)" }
            }
        }
        'transcript' {
            _ai-cli-need 'Start-AiTranscript' $cmd
            $sub = if ($pos.Count) { $pos[0].ToLower() } else { 'status' }
            switch ($sub) {
                'on'     { $r = Start-AiTranscript -PassThru; if ($json) { _ai-cli-json $r } elseif ($r) { Write-Output "transcript on: $($r.Path)" } }
                'off'    { $r = Stop-AiTranscript -PassThru;  if ($json) { _ai-cli-json $r } elseif ($r) { Write-Output "transcript off: $($r.Path)" } else { Write-Output 'no transcript running in this shell' } }
                'status' { $r = Get-AiTranscript; if ($json) { _ai-cli-json $r } elseif ($r) { $r | ForEach-Object { Write-Output ("{0}  {1}" -f $_.Tab, $_.Path) } } else { Write-Output 'no transcripts running' } }
                default  { throw "transcript: unknown subcommand '$sub' (on|off|status)" }
            }
        }
        'clean' {
            _ai-cli-need 'Clear-AiState' $cmd
            $r = Clear-AiState -WhatIf:(_s 'whatif') -PassThru -Quiet:$json
            if ($json) { _ai-cli-json $r }
        }
        'watch' {
            _ai-cli-need 'Watch-AiCommand' $cmd
            if ($pos.Count -lt 2) { throw 'watch needs an interval and a command: aiagents watch 5s [-diff] "git status --short"' }
            $every = $pos[0]
            $line = ($pos | Select-Object -Skip 1) -join ' '
            $wp = @{ Every = $every; Diff = (_s 'diff'); ScriptBlock = [scriptblock]::Create($line) }
            if (_p 'iterations') { $wp.Iterations = [int](_p 'iterations') }
            Watch-AiCommand @wp
        }
        'remind' {
            _ai-cli-need 'Add-AiReminder' $cmd
            if ($pos.Count -lt 2) { throw 'remind needs a time and a text: aiagents remind 20m "stretch"  |  aiagents remind 09:30 "standup"' }
            $r = Add-AiReminder -When $pos[0] -Text (($pos | Select-Object -Skip 1) -join ' ') -Name (_p 'name')
            if ($json) { _ai-cli-json $r } else { Write-Output ("reminder {0} at {1}: {2}" -f $r.id, $r.next, $r.text) }
        }
        'notes' {
            _ai-cli-need 'Get-AiNote' $cmd
            if ($json) { _ai-cli-json (Get-AiNote -Keep:(_s 'keep') -PassThru -Quiet) 3 } else { Get-AiNote -Keep:(_s 'keep') }
        }
        default {
            _ai-cli-help
            throw "aiagents: unknown command '$cmd' (see the index above, or 'aiagents help <command>')"
        }
    }
}

function _ai-is-elevated {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Start-AiShell {
    <#.SYNOPSIS Open one AI PowerShell tab with its provider-neutral footer.#>
    [CmdletBinding()]
    param([string]$Name, [switch]$Admin, [string]$Launch, [double]$PanelSize = 0)
    if (Test-AiSilent) { throw 'A visible AI PowerShell tab must be opened from an interactive terminal.' }
    $wt = Get-Command wt.exe -CommandType Application -ErrorAction Stop
    $initScript = Join-Path $script:AiHome 'bin\aipwsh-init.ps1'
    $pwsh = (Get-Command pwsh.exe -CommandType Application -ErrorAction Stop).Source
    if (-not $PSBoundParameters.ContainsKey('Admin') -and (_ai-is-elevated)) { $Admin = $true }
    $profileName = if ($Admin) { 'AI PowerShell (Admin)' } else { 'AI PowerShell' }
    $tabColor = if ($Admin) { $script:AiTabColorAdmin } else { $script:AiTabColorNormal }
    $arguments = @('-w', '0', 'new-tab', '--profile', $profileName, '--tabColor', $tabColor)
    if ($Name) {
        if ($Name.Contains('"')) { throw 'A tab name cannot contain a double quote.' }
        $arguments += @('--title', $Name)
    }
    # The tab and its footer are created in one Terminal command, so the footer
    # lands in this new tab whichever tab has focus (see _ai-own-tab-in-front).
    $token = [guid]::NewGuid().ToString('n')
    if ($Admin) {
        # Admin = the non-elevated aipwsh-admin.ps1 launcher: it opens this tab's footer itself and runs the elevated shell via sudo inline.
        $arguments += @($pwsh, '-NoProfile', '-NoLogo', '-File', (Join-Path $script:AiHome 'bin\aipwsh-admin.ps1'))
        if ($Launch) { $arguments += @('-LaunchB64', [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Launch))) }
        if ($PanelSize -gt 0) { $arguments += @('-PanelSize', $PanelSize.ToString([Globalization.CultureInfo]::InvariantCulture)) }
        _ai-invoke-terminal-args -Executable $wt.Source -Arguments $arguments
        return
    }
    $arguments += @($pwsh, '-NoProfile', '-NoLogo', '-NoExit', '-File', $initScript, '-NoPanel', '-TabToken', $token)
    if ($Launch) { $arguments += @('-LaunchB64', [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Launch))) }
    if ($PanelSize -le 0) { $PanelSize = _ai-config-panel-size }
    $node = (Get-Command node.exe -CommandType Application -ErrorAction Stop).Source
    $footerProfile = if ($Admin) { 'AI PowerShell Footer (Admin)' } else { 'AI PowerShell Footer' }
    $arguments += @(';', 'split-pane', '-H', '--size', $PanelSize.ToString('0.00', [Globalization.CultureInfo]::InvariantCulture),
        '--profile', $footerProfile, '--tabColor', $tabColor, $node, (Join-Path $script:AiHome 'bin\footer-view.cjs'), '--tab-token', $token,
        ';', 'move-focus', 'up')
    _ai-invoke-terminal-args -Executable $wt.Source -Arguments $arguments
}

function Show-AiAgentsBanner {
    <#
    .SYNOPSIS
      One line proving the toolkit is active in this shell. The command hints
      print once per machine (until %LOCALAPPDATA%\AIAgents\first-run exists),
      or on demand with -Hints.
    #>
    [CmdletBinding()] param([switch]$Full, [switch]$Hints)
    $home0 = if ($env:AIAGENTS_HOME) { $env:AIAGENTS_HOME } else { $script:AiHome }
    $ver = ''
    try { $ver = (Import-PowerShellDataFile (Join-Path $home0 'AIAgents.psd1')).ModuleVersion } catch { }
    $isAiTab = [bool]$env:AIAGENTS_TAB
    $E = [char]27
    $tag = if ($isAiTab) { "$E[38;5;80m>> AI PowerShell$E[0m" } else { "$E[38;5;80mAIAgents$E[0m" }
    Write-Host ("{0} {1}  -  aiagents help" -f $tag, $ver) -ForegroundColor DarkGray
    $stateDir = Join-Path $env:LOCALAPPDATA 'AIAgents'
    $flag = Join-Path $stateDir 'first-run'
    if ($Hints -or -not (Test-Path -LiteralPath $flag)) {
        Write-Host "   agents | usage | top | tabs | tabname <name> | aitimer <in> | aicron `"<expr>`" | jobs | remind | watch | aiagents help" -ForegroundColor DarkGray
        Write-Host "   (hints shown once; aiagents help brings them back)" -ForegroundColor DarkGray
        try {
            if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Force -Path $stateDir -ErrorAction SilentlyContinue | Out-Null }
            [IO.File]::WriteAllText($flag, (Get-Date).ToString('o'))
        } catch { }
    }
}

function Test-AiAgents {
    <#.SYNOPSIS Is the toolkit loaded here? Returns a small status object.#>
    [CmdletBinding()] param()
    $home0 = if ($env:AIAGENTS_HOME) { $env:AIAGENTS_HOME } else { $script:AiHome }
    $ver = $null
    try { $ver = (Import-PowerShellDataFile (Join-Path $home0 'AIAgents.psd1')).ModuleVersion } catch { }
    [pscustomobject]@{
        Loaded  = [bool](Get-Command Get-AiAgent -ErrorAction SilentlyContinue)
        Home    = $home0
        Version = $ver
        AiTab   = [bool]$env:AIAGENTS_TAB      # opened via the "AI PowerShell" profile
        Silent  = (Test-AiSilent)
        SilentPersisted = (_ai-silent-persisted)   # AIAGENTS_SILENT set at user scope: every new shell is silent
        Panel   = (-not [bool]$env:AIAGENTS_NO_PANEL)
    }
}

# ---------------------------------------------------------------------------
# Tab completion. `aiagents <tab>` completes the verb, then per verb: job ids
# after run|remove|log, subcommands after scheduler|silent|transcript, and the
# verb's own flags. Plus the object commands people call by hand.
# ---------------------------------------------------------------------------
function _ai-complete {
    param([string[]]$Values, [string]$Word, [hashtable]$Tips = @{})
    foreach ($v in $Values) {
        if ($v.StartsWith($Word, [System.StringComparison]::OrdinalIgnoreCase)) {
            $tip = if ($Tips.ContainsKey($v)) { $Tips[$v] } else { $v }
            [System.Management.Automation.CompletionResult]::new($v, $v, 'ParameterValue', $tip)
        }
    }
}

function _ai-complete-jobids {
    param([string]$Word)
    $tips = @{}; $ids = @()
    foreach ($j in @(Get-AiJob -IncludeDone)) { $ids += $j.Id; $tips[$j.Id] = "$($j.Name) [$($j.Type)] $($j.State)" }
    _ai-complete -Values $ids -Word $Word -Tips $tips
}

Register-ArgumentCompleter -CommandName 'Invoke-AIAgents', 'aiagents' -ParameterName 'Args' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    $words = @($commandAst.CommandElements | Select-Object -Skip 1 | ForEach-Object { $_.Extent.Text })
    if ($wordToComplete -and $words.Count -and $words[-1] -eq $wordToComplete) { $words = @($words | Select-Object -SkipLast 1) }
    $m = _ai-cli-manifest
    $verbs = @($m.commands | Where-Object { -not $_.interactive } | ForEach-Object { $_.name })
    if ($words.Count -eq 0) {
        $tips = @{}; foreach ($e in $m.commands) { $tips[$e.name] = $e.summary }
        _ai-complete -Values $verbs -Word $wordToComplete -Tips $tips
        return
    }
    $verb = $words[0].ToLower()
    $prev = $words[-1].ToLower()
    if ($verb -in 'run', 'remove', 'log' -and ($words.Count -eq 1 -or $prev -eq '-id') -and $wordToComplete -notlike '-*') {
        _ai-complete-jobids -Word $wordToComplete
        return
    }
    $subs = @()
    if ($words.Count -eq 1) {
        $subs = switch ($verb) {
            'help'       { $verbs }
            'scheduler'  { 'start', 'stop', 'status', 'install', 'uninstall' }
            'silent'     { 'on', 'off', 'status' }
            'transcript' { 'on', 'off', 'status' }
            default      { @() }
        }
    }
    if ($subs.Count) { _ai-complete -Values @($subs) -Word $wordToComplete; if ($wordToComplete -notlike '-*') { return } }
    $e = $m.commands | Where-Object { $_.name -eq $verb } | Select-Object -First 1
    if ($e) {
        $flags = @($e.flags | ForEach-Object { ($_ -split '[ |(]')[0] } | Where-Object { $_ -like '-*' } | Where-Object { $_ -notin $words } | Select-Object -Unique)
        _ai-complete -Values $flags -Word $wordToComplete
    }
}

Register-ArgumentCompleter -CommandName 'Remove-AiJob' -ParameterName 'Id' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    _ai-complete-jobids -Word $wordToComplete
}

Register-ArgumentCompleter -CommandName 'Stop-AiAgent' -ParameterName 'Id' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    $agents = if ((Get-Command Get-AiAgent).Parameters.ContainsKey('Cached')) { @(Get-AiAgent -Cached -All) } else { @(Get-AiAgent -All) }
    $tips = @{}; $ids = @()
    foreach ($a in ($agents | Where-Object { $_.Kind -eq 'agent' -and -not $_.IsSelfChain })) { $ids += "$($a.Pid)"; $tips["$($a.Pid)"] = "$($a.Brand) $($a.Model) $($a.Task)".Trim() }
    _ai-complete -Values $ids -Word $wordToComplete -Tips $tips
}

Register-ArgumentCompleter -CommandName 'Get-AiAgent' -ParameterName 'Brand' -ScriptBlock {
    param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)
    _ai-complete -Values @(Get-AiAgentRule | ForEach-Object { $_.Brand } | Select-Object -Unique) -Word $wordToComplete
}

Set-Alias -Name aiagents -Value Invoke-AIAgents -Scope Global -Force
Set-Alias -Name aipwsh   -Value Start-AiShell   -Scope Global -Force
