#requires -Version 7.0
<#
.SYNOPSIS
  Wire AIAgents into this machine: PowerShell profile, Claude Code status line,
  and the "AI PowerShell" Windows Terminal profile. -Uninstall takes it all out.
.DESCRIPTION
  Idempotent. Run again after pulling; it rewrites its own managed blocks and
  leaves everything else alone. Every write goes through ShouldProcess, so
  -WhatIf shows exactly what would change.
.PARAMETER ProfilePath
  Which profile to edit. Defaults to $PROFILE.CurrentUserAllHosts.
.PARAMETER NoProfileBlock
  Do not add the managed block to the profile (and strip any old one). Use this
  when you work from the "AI PowerShell" tab: its init script (bin\aipwsh-init.ps1)
  loads your profile and then the module itself, so the block would import it
  twice. Normal tabs then stay plain PowerShell.
.PARAMETER SkipStatusLine
  Do not touch ~/.claude/settings.json.
.PARAMETER WindowsTerminalProfile
  Ensure the "AI PowerShell" Windows Terminal profile exists (default on).
  -WindowsTerminalProfile:$false to skip. defaultProfile is never changed.
.PARAMETER Uninstall
  Reverse everything, in order: close panels, stop the scheduler, remove the
  logon task, strip the profile block, remove the status line (only if it is
  ours), remove the Windows Terminal profile (only if this script created it),
  delete the state dir (unless -KeepState), clear the AIAGENTS_SILENT user env
  var, remove the Start Menu shortcut (only if this script created it).
.PARAMETER StartMenuShortcut
  Create an "AI PowerShell" Start Menu shortcut that opens the working pane and
  footer together (silent pythonw launcher). Off by default.
.PARAMETER ReplaceStatusLine
  Replace an existing Claude Code statusLine that is not this toolkit's (a backup
  is kept). Without it, a foreign status line is left alone.
.PARAMETER KeepState
  With -Uninstall: keep %LOCALAPPDATA%\AIAgents (jobs, subscriptions, caches).
.PARAMETER SettingsPath
  Claude Code settings.json to edit (default ~/.claude/settings.json). For tests.
.PARAMETER TerminalSettingsPath
  Windows Terminal settings.json to edit (default: the packaged one). For tests.
.PARAMETER StateDir
  State dir (default %LOCALAPPDATA%\AIAgents). For tests.
.EXAMPLE
  .\install.ps1
.EXAMPLE
  .\install.ps1 -NoProfileBlock
.EXAMPLE
  .\install.ps1 -Uninstall -WhatIf
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Install')]
param(
    [Parameter(ParameterSetName = 'Install')][switch]$Install,
    [Parameter(ParameterSetName = 'Install')][switch]$NoProfileBlock,
    [Parameter(ParameterSetName = 'Install')][switch]$WindowsTerminalProfile = $true,
    [Parameter(ParameterSetName = 'Install')][switch]$StartMenuShortcut,
    [Parameter(ParameterSetName = 'Install')][switch]$ReplaceStatusLine,
    [Parameter(ParameterSetName = 'Uninstall', Mandatory)][switch]$Uninstall,
    [Parameter(ParameterSetName = 'Uninstall')][switch]$KeepState,
    [string]$ProfilePath,
    [switch]$SkipStatusLine,
    [string]$SettingsPath,
    [string]$TerminalSettingsPath,
    [string]$StateDir
)

$root = $PSScriptRoot
$manifest = Join-Path $root 'AIAgents.psd1'
if (-not (Test-Path -LiteralPath $manifest)) { throw "AIAgents.psd1 not found next to install.ps1 ($root)" }

if (-not $ProfilePath) { $ProfilePath = $PROFILE.CurrentUserAllHosts }
if (-not $SettingsPath) { $SettingsPath = Join-Path $env:USERPROFILE '.claude\settings.json' }
if (-not $TerminalSettingsPath) { $TerminalSettingsPath = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json' }
if (-not $StateDir) { $StateDir = Join-Path $env:LOCALAPPDATA 'AIAgents' }
$installRecord = Join-Path $StateDir 'install.json'     # what this script created, so -Uninstall removes only that
$wtProfileName = 'AI PowerShell'
$statusLineScript = Join-Path $root 'statusline\claude.ps1'
$aiShortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\AI PowerShell.lnk'

$BEGIN = '# >>> AIAgents >>>'
$END   = '# <<< AIAgents <<<'
$rootEsc = $root -replace "'", "''"      # the block quotes it with single quotes

$block = @"
$BEGIN
# Cross-brand AI agent visibility. Managed by AIAgents\install.ps1 - edits
# between these markers are overwritten on the next install.
`$env:AIAGENTS_HOME = '$rootEsc'
`$aiAgentsManifest = Join-Path `$env:AIAGENTS_HOME 'AIAgents.psd1'
if (Test-Path -LiteralPath `$aiAgentsManifest) {
    Import-Module `$aiAgentsManifest -DisableNameChecking -Global -ErrorAction SilentlyContinue
    # The toolkit never wraps your launchers and never auto-opens a panel: that
    # spawned a pwsh per AI launch and froze the PC. Nothing routine spawns a
    # process. A live panel is an explicit action only: run `aitab`.
    # One line so you can always tell the toolkit is active in this shell.
    if (Get-Command Show-AiAgentsBanner -ErrorAction SilentlyContinue) { Show-AiAgentsBanner }
}
$END
"@

# ---- helpers ----------------------------------------------------------------
function _ai-backup {
    # Keep timestamped rollback copies; never silently prune owner history.
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    Copy-Item -LiteralPath $Path -Destination "$Path.bak-aiagents-$(Get-Date -Format yyyyMMdd-HHmmssfffffff)"
    $leaf = Split-Path -Leaf $Path
    $olds = @(Get-ChildItem -LiteralPath (Split-Path -Parent $Path) -Filter "$leaf.bak-aiagents-*" -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    # Preserve rollback history; installation never prunes the owner's backups.
}
function _ai-read-json {
    # An empty or missing file is an empty object, not $null (ConvertFrom-Json
    # gives nothing for '' and Add-Member would then fail).
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{} }
    $obj = $null
    try { $obj = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { throw "cannot parse $Path as JSON: $($_.Exception.Message)" }
    return ($obj ?? [pscustomobject]@{})
}
function _ai-detect-encoding {
    # The encoding the file was written in, so it goes back the same way: a BOM
    # decides; otherwise valid UTF-8 stays UTF-8 (no BOM) and anything else is
    # the system ANSI code page. A new file is UTF-8 without BOM.
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return [Text.UTF8Encoding]::new($false) }
    $b = [IO.File]::ReadAllBytes($Path)
    if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { return [Text.UTF8Encoding]::new($true) }
    if ($b.Length -ge 2 -and $b[0] -eq 0xFF -and $b[1] -eq 0xFE) { return [Text.UnicodeEncoding]::new($false, $true) }
    if ($b.Length -ge 2 -and $b[0] -eq 0xFE -and $b[1] -eq 0xFF) { return [Text.UnicodeEncoding]::new($true, $true) }
    try { [void][Text.UTF8Encoding]::new($false, $true).GetString($b); return [Text.UTF8Encoding]::new($false) } catch { }
    try {
        [Text.Encoding]::RegisterProvider([Text.CodePagesEncodingProvider]::Instance)
        return [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage)
    } catch { return [Text.Encoding]::Latin1 }
}
function _ai-strip-block {
    # Remove every block we ever wrote - including one from before the project
    # was renamed (AiAgents) - and a truncated one (BEGIN with no END: the marker
    # line plus the non-blank lines under it; our block has no blank lines), so
    # blocks cannot accumulate whatever state the file is in.
    param([string]$Text)
    $t = [regex]::Replace($Text, '(?s)\r?\n?# >>> A[Ii]Agents >>>.*?# <<< A[Ii]Agents <<<\r?\n?', "`r`n")
    $t = [regex]::Replace($t, '(?m)^# >>> A[Ii]Agents >>>[^\r\n]*(?:\r?\n(?![ \t]*\r?$)[^\r\n]+)*\r?\n?', '')
    return $t
}
function _ai-write-text {
    param([string]$Path, [string]$Text, [Text.Encoding]$Encoding)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [IO.File]::WriteAllText($Path, $Text, $Encoding)
}
function _ai-read-record { try { $r = _ai-read-json $installRecord; if ($r) { return $r } } catch { }; return [pscustomobject]@{} }
function _ai-write-record {
    param($Record)
    if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Force -Path $StateDir | Out-Null }
    $Record | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $installRecord -Encoding utf8
}

# =============================================================================
# UNINSTALL
# =============================================================================
if ($Uninstall) {
    Write-Host "uninstalling AIAgents ($root)" -ForegroundColor White

    # 1. panels: ask each to close itself (the module knows how to find them)
    if ($PSCmdlet.ShouldProcess('AI panels (all tabs)', 'Ask to close')) {
        try {
            Import-Module $manifest -DisableNameChecking -ErrorAction Stop
            if (Get-Command Stop-AiPanel -ErrorAction SilentlyContinue) { Stop-AiPanel -All }
        } catch { Write-Host "  could not load the module to close panels: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    # 2. scheduler daemon
    if ($PSCmdlet.ShouldProcess('AIAgents scheduler', 'Stop')) {
        try { if (Get-Command Stop-AiScheduler -ErrorAction SilentlyContinue) { Stop-AiScheduler } else { Set-Content -LiteralPath (Join-Path $StateDir 'scheduler.stop') -Value 'stop' -Encoding ascii } } catch { }
    }
    # 3. logon task
    if ($PSCmdlet.ShouldProcess("scheduled task 'AIAgents Scheduler'", 'Unregister')) {
        try { if (Get-Command Unregister-AiSchedulerAtLogon -ErrorAction SilentlyContinue) { Unregister-AiSchedulerAtLogon } else { Unregister-ScheduledTask -TaskName 'AIAgents Scheduler' -Confirm:$false -ErrorAction SilentlyContinue } } catch { }
    }
    # 4. profile block
    if (Test-Path -LiteralPath $ProfilePath) {
        $existing = [IO.File]::ReadAllText($ProfilePath)
        $stripped = (_ai-strip-block $existing)
        if ($stripped -ne $existing) {
            if ($PSCmdlet.ShouldProcess($ProfilePath, 'Remove AIAgents profile block')) {
                _ai-backup $ProfilePath
                _ai-write-text $ProfilePath $stripped.TrimEnd() (_ai-detect-encoding $ProfilePath)
                Write-Host "  profile block removed: $ProfilePath" -ForegroundColor Green
            }
        } else { Write-Host "  profile: no AIAgents block in $ProfilePath" -ForegroundColor DarkGray }
    }
    # 5. Claude Code status line - only when it is ours
    if (Test-Path -LiteralPath $SettingsPath) {
        try {
            $json = _ai-read-json $SettingsPath
            $cmd = "$($json.statusLine.command)"
            if ($cmd -match 'claude\.ps1|claude-statusline\.pyw') {
                if ($PSCmdlet.ShouldProcess($SettingsPath, 'Remove statusLine')) {
                    _ai-backup $SettingsPath
                    $json.PSObject.Properties.Remove('statusLine')
                    $json | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $SettingsPath -Encoding utf8
                    Write-Host "  claude status line removed: $SettingsPath" -ForegroundColor Green
                }
            } elseif ($cmd) { Write-Host "  claude status line is not ours - left alone ($cmd)" -ForegroundColor DarkGray }
        } catch { Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    # 6. Windows Terminal profile - only when this script created it
    $rec = _ai-read-record
    $ownedProfiles = @($rec.wtProfile, $rec.wtAdminProfile, $rec.wtFooterProfile, $rec.wtAdminFooterProfile | Where-Object { $_ -and $_.created })
    if ($ownedProfiles.Count -and (Test-Path -LiteralPath $TerminalSettingsPath)) {
        try {
            $wt = _ai-read-json $TerminalSettingsPath
            $ownedGuids = @($ownedProfiles | ForEach-Object { "$($_.guid)" })
            $list = @($wt.profiles.list)
            $mine = @($list | Where-Object { "$($_.guid)" -in $ownedGuids })
            if ($mine) {
                if ($PSCmdlet.ShouldProcess($TerminalSettingsPath, "Remove Windows Terminal profile '$wtProfileName'")) {
                    _ai-backup $TerminalSettingsPath
                    $wt.profiles.list = @($list | Where-Object { $_ -notin $mine })
                    if ("$($wt.defaultProfile)" -in @($mine | ForEach-Object { "$($_.guid)" })) {
                        # it was the default: fall back to the stock PowerShell profile, else the first visible one
                        $fallback = @($wt.profiles.list | Where-Object { "$($_.source)" -eq 'Windows.Terminal.PowershellCore' }) + @($wt.profiles.list | Where-Object { -not $_.hidden })
                        if ($fallback) { $wt.defaultProfile = "$($fallback[0].guid)" } else { $wt.PSObject.Properties.Remove('defaultProfile') }
                        Write-Host "  defaultProfile pointed at '$wtProfileName' - reset to $($wt.defaultProfile)" -ForegroundColor Yellow
                    }
                    $wt | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath $TerminalSettingsPath -Encoding utf8
                    Write-Host "  windows terminal profile '$wtProfileName' removed" -ForegroundColor Green
                }
            }
        } catch { Write-Host "  windows terminal: $($_.Exception.Message)" -ForegroundColor Yellow }
    } elseif (Test-Path -LiteralPath $TerminalSettingsPath) {
        Write-Host "  windows terminal profile '$wtProfileName' was not created by install.ps1 - left alone" -ForegroundColor DarkGray
    }
    # 7. state dir (read the install record first: step 9 needs it)
    $shortcutCreated = [bool](_ai-read-record).startMenuShortcut.created
    if (Test-Path -LiteralPath $StateDir) {
        if ($KeepState) { Write-Host "  state kept: $StateDir" -ForegroundColor DarkGray }
        elseif ($PSCmdlet.ShouldProcess($StateDir, 'Delete state directory')) {
            Remove-Item -LiteralPath $StateDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Host "  state removed: $StateDir" -ForegroundColor Green
        }
    }
    # 8. user-scope env var
    if ($null -ne [Environment]::GetEnvironmentVariable('AIAGENTS_SILENT', 'User')) {
        if ($PSCmdlet.ShouldProcess('AIAGENTS_SILENT (User environment)', 'Remove')) {
            [Environment]::SetEnvironmentVariable('AIAGENTS_SILENT', $null, 'User')
            Write-Host '  AIAGENTS_SILENT user env var removed' -ForegroundColor Green
        }
    }
    # 9. Start Menu shortcut - only when this script created it
    if ($shortcutCreated -and (Test-Path -LiteralPath $aiShortcut)) {
        if ($PSCmdlet.ShouldProcess($aiShortcut, 'Remove Start Menu shortcut')) {
            Remove-Item -LiteralPath $aiShortcut -Force
            Write-Host "  shortcut removed: $aiShortcut" -ForegroundColor Green
        }
    }
    Write-Host 'done. Open a new shell; nothing of AIAgents loads any more.' -ForegroundColor White
    return
}

# =============================================================================
# INSTALL
# =============================================================================
$rec = _ai-read-record

# ---- profile ---------------------------------------------------------------
$dir = Split-Path -Parent $ProfilePath
if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }

$existing = if (Test-Path -LiteralPath $ProfilePath) { [IO.File]::ReadAllText($ProfilePath) } else { '' }
$stripped = _ai-strip-block $existing
$updated = if ($NoProfileBlock) { $stripped.TrimEnd() } else { ($stripped.TrimEnd() + "`r`n`r`n" + $block + "`r`n").TrimStart() }
if ($existing -eq $updated -or ($NoProfileBlock -and $existing.TrimEnd() -eq $updated)) {
    Write-Host "profile already as wanted: $ProfilePath" -ForegroundColor DarkGray
} elseif ($PSCmdlet.ShouldProcess($ProfilePath, $(if ($NoProfileBlock) { 'Remove AIAgents profile block' } else { 'Write AIAgents profile block' }))) {
    _ai-backup $ProfilePath
    _ai-write-text $ProfilePath $updated (_ai-detect-encoding $ProfilePath)
    Write-Host "profile $(if ($NoProfileBlock) { 'block removed' } else { 'wired' }): $ProfilePath" -ForegroundColor Green
}

# ---- Claude Code status line ----------------------------------------------
# Claude Code is the only CLI here with a scriptable status line, so it is the
# only one that can render agents inside its own TUI. Everything else gets the
# same view from `aitab`'s panel pane instead.
if (-not $SkipStatusLine) {
    if (Test-Path -LiteralPath (Split-Path -Parent $SettingsPath)) {
        $json = _ai-read-json $SettingsPath
        $cur = "$($json.statusLine.command)"
        . (Join-Path $root 'src\hidden.ps1')
        $pythonw = Get-AiPythonw   # throws with install guidance when Python is missing
        $statusCommand = '"' + $pythonw + '" "' + (Join-Path $root 'bin\claude-statusline.pyw') + '"'
        # Idempotent: leave the tested GUI-subsystem launcher alone.
        if ($cur -eq $statusCommand) {
            Write-Host "claude status line already wired: $SettingsPath" -ForegroundColor DarkGray
        } elseif ($cur -and $cur -notmatch 'claude\.ps1|claude-statusline' -and -not $ReplaceStatusLine) {
            Write-Host "claude status line left alone: $SettingsPath already has a status line that is not this toolkit's (use -ReplaceStatusLine to replace it)" -ForegroundColor Yellow
        } else {
            # Keep whatever refresh interval the owner already chose; default to a lazy
            # hour. Every render spawns one hidden pwsh per session, so a short
            # interval times ten sessions is a resource storm (seen 2026-09-29).
            $refresh = 3600
            try { if ($json.statusLine -and $json.statusLine.refreshInterval) { $refresh = [int]$json.statusLine.refreshInterval } } catch { }
            $json | Add-Member -NotePropertyName statusLine -NotePropertyValue ([pscustomobject]@{
                type = 'command'
                command = $statusCommand
                padding = 0
                refreshInterval = $refresh
            }) -Force
            if ($PSCmdlet.ShouldProcess($SettingsPath, 'Set statusLine')) {
                _ai-backup $SettingsPath
                $json | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $SettingsPath -Encoding utf8
                Write-Host "claude status line wired: $SettingsPath" -ForegroundColor Green
                Write-Host 'note: a custom status line replaces most footer key hints (esc to interrupt, ? for shortcuts, hold space to speak). The features still work.' -ForegroundColor DarkGray
            }
        }
    } else {
        Write-Host 'claude code not found - skipping status line' -ForegroundColor DarkGray
    }
}

# ---- Windows Terminal "AI PowerShell" profile -------------------------------
# The fork's tab: pwsh that runs bin\aipwsh-init.ps1 (your profile, then the
# module, hooks and panel). -File runs the script in the global scope, so what
# it defines stays for the session. Matched by name; defaultProfile is never
# touched. The record of whether WE created it is what lets -Uninstall remove
# it without taking a profile the owner made by hand.
if ($WindowsTerminalProfile) {
    if (Test-Path -LiteralPath $TerminalSettingsPath) {
        try {
            $wt = _ai-read-json $TerminalSettingsPath
            if (-not $wt.profiles -or $wt.profiles -is [array]) { throw 'unsupported Terminal profiles layout' }
            if ($null -eq $wt.profiles.list) { $wt.profiles | Add-Member -NotePropertyName list -NotePropertyValue @() -Force }
            $pwsh = (Get-Command pwsh.exe -CommandType Application -ErrorAction Stop).Source
            $base = '"' + $pwsh + '" -NoProfile -NoLogo -NoExit -File "' + (Join-Path $root 'bin\aipwsh-init.ps1') + '"'
            # The Admin profile is NOT elevate:true: it runs bin\aipwsh-admin.ps1 non-elevated, which starts the elevated
            # shell with sudo inline in the same window, so admin and normal tabs sit side by side. Its colour is light red.
            $adminCommand = '"' + $pwsh + '" -NoProfile -NoLogo -File "' + (Join-Path $root 'bin\aipwsh-admin.ps1') + '"'
            $specs = @(
                @{ Name='AI PowerShell'; Key='wtProfile'; Command=$base; Color='#00A899'; Background='#10171C' },
                @{ Name='AI PowerShell (Admin)'; Key='wtAdminProfile'; Command=$adminCommand; Color='#E57373'; Background='#10171C' },
                @{ Name='AI PowerShell Footer'; Key='wtFooterProfile'; Command=$base; Color='#00A899'; Background='#10171C'; Footer=$true },
                @{ Name='AI PowerShell Footer (Admin)'; Key='wtAdminFooterProfile'; Command=$base; Color='#E57373'; Background='#10171C'; Footer=$true }
            )
            foreach ($spec in $specs) {
                $mine = @($wt.profiles.list | Where-Object name -eq $spec.Name) | Select-Object -First 1
                $created = -not $mine
                # Never overwrite a profile of the same name that this script did not create.
                if ($mine -and "$($rec.($spec.Key).guid)" -ne "$($mine.guid)") {
                    Write-Host "  Windows Terminal profile '$($spec.Name)' exists and was not created by install.ps1 - left alone" -ForegroundColor Yellow
                    continue
                }
                if ($PSCmdlet.ShouldProcess($TerminalSettingsPath, "Configure '$($spec.Name)'")) {
                    _ai-backup $TerminalSettingsPath
                    if (-not $mine) {
                        $mine = [pscustomobject]@{ name=$spec.Name; guid=('{' + [guid]::NewGuid().ToString() + '}'); hidden=[bool]$spec.Footer }
                        $wt.profiles.list = @($wt.profiles.list) + @($mine)
                    }
                    foreach ($property in @{ commandline=$spec.Command; elevate=[bool]$spec.Elevated; tabColor=$spec.Color; background=$spec.Background; scrollbarState='always'; historySize=32767; showMarksOnScrollbar=$true }.GetEnumerator()) {
                        $mine | Add-Member -NotePropertyName $property.Key -NotePropertyValue $property.Value -Force
                    }
                    $mine | Add-Member -NotePropertyName hidden -NotePropertyValue ([bool]$spec.Footer) -Force
                    if ($spec.Footer) { $mine | Add-Member -NotePropertyName font -NotePropertyValue ([pscustomobject]@{size=10}) -Force }
                    # The owner's prompt emits Terminal shell-integration marks;
                    # let clicks move the command-line cursor in both AI profiles.
                    $mine | Add-Member -NotePropertyName 'experimental.repositionCursorWithMouse' -NotePropertyValue $true -Force
                    $wt | ConvertTo-Json -Depth 32 | Set-Content -LiteralPath $TerminalSettingsPath -Encoding utf8
                    $previous = $rec.($spec.Key)
                    $record = [pscustomobject]@{guid="$($mine.guid)";created=($created -or [bool]$previous.created);at=(Get-Date).ToString('o')}
                    $rec | Add-Member -NotePropertyName $spec.Key -NotePropertyValue $record -Force
                }
            }
            if ($PSCmdlet.ShouldProcess($installRecord, 'Record installed profiles')) { _ai-write-record $rec }
        } catch { throw "Windows Terminal profile configuration failed: $($_.Exception.Message)" }
    } else {
        Write-Host 'Windows Terminal settings not found; profile installation skipped.' -ForegroundColor DarkGray
    }
}

# The taskbar/Start Menu entry launches both panes in one wt.exe command. A
# pane opened later with "-w 0" can land in a different Terminal window when
# the shortcut has just created a new one.
# Opt-in (-StartMenuShortcut). An existing shortcut this script did not create is left alone.
if (-not $Uninstall -and $StartMenuShortcut) {
    $rec = _ai-read-record
    $ours = [bool]$rec.startMenuShortcut.created
    if ((Test-Path -LiteralPath $aiShortcut) -and -not $ours) {
        Write-Host "Start Menu shortcut exists and was not created by install.ps1 - left alone: $aiShortcut" -ForegroundColor Yellow
    } elseif ($PSCmdlet.ShouldProcess($aiShortcut, 'Create AI PowerShell Start Menu shortcut')) {
        . (Join-Path $root 'src\hidden.ps1')
        $pythonw = Get-AiPythonw
        $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($aiShortcut)
        $shortcut.TargetPath = $pythonw
        $shortcut.Arguments = '"' + (Join-Path $root 'bin\open-aipwsh.pyw') + '" --window new'
        $shortcut.WorkingDirectory = $env:USERPROFILE
        $shortcut.Save()
        $rec | Add-Member -NotePropertyName startMenuShortcut -NotePropertyValue ([pscustomobject]@{ created = $true; at = (Get-Date).ToString('o') }) -Force
        _ai-write-record $rec
    }
}

Write-Host ''
Write-Host 'open a new shell, then try:' -ForegroundColor White
Write-Host '  agents                    every AI agent, grouped by tab' -ForegroundColor DarkGray
Write-Host '  tabname "my work"         name this tab' -ForegroundColor DarkGray
Write-Host '  aitab "my work" -Launch codex   AI tab with a compact footer pane' -ForegroundColor DarkGray
Write-Host '  usage                     quota per provider and premium pool' -ForegroundColor DarkGray
if ($NoProfileBlock) { Write-Host '  (no profile block: use the "AI PowerShell" tab, or Import-Module the manifest by path)' -ForegroundColor DarkGray }
