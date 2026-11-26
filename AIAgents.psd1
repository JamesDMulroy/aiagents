@{
    RootModule        = 'AIAgents.psm1'
    ModuleVersion     = '0.2.0'
    GUID              = 'b2f0c6de-6a4f-4a2e-9d1f-2a7c5f0e91a4'
    Author            = 'James Mulroy'
    Description       = 'Run many AI coding agents of any brand as one team: see every agent, track quota, gate oversized work and clean up after agents.'
    PowerShellVersion = '7.2'

    FunctionsToExport = @(
        'Get-AiAgent', 'Show-AiAgent', 'Watch-AiAgent', 'Stop-AiAgent', 'Get-AiAgentSnapshot'
        'Get-AiAgentRule', 'Get-AiTabProcess'
        'Get-AiTab', 'Register-AiTab', 'Set-AiTabName', 'Get-AiTerminalTitle', 'Protect-AiSession', 'Unprotect-AiSession', 'Test-AiProtected', 'Get-AiProtectedPid'
        'Get-AiUsage', 'Get-AiUsageTable', 'Get-AiUsageGrid', 'Show-AiUsage', 'Get-CodexExe', 'Update-AiUsageCache', 'Get-CodexUsage', 'Get-ClaudeUsage', 'Format-AiUsageCell', 'Get-AiSubscriptions', 'Register-AiSubscription', 'Update-AiUsageIfStale'
        'Get-AiThreadCache', 'ConvertFrom-CodexRateLimits', 'ConvertFrom-CodexThreads'
        'Get-AiAccount', 'Get-AiAccountSource', 'Resolve-AiClaudeAccount', 'Get-AiAccountByConfigDir', 'Get-AiAccountDisplay'
        'Start-AiTab', 'Show-AiPanel', 'Start-AiPanelHere', 'Start-AiPanelEverywhere', 'Stop-AiPanel', 'Register-AiLaunchHook', 'Initialize-AiShellPanel', 'Write-AiTabTokenFile', 'Read-AiTabTokenFile', 'Resolve-AiTabOwner', 'Start-AiAdminShell'
        'New-AiTimer', 'New-AiCron', 'Get-AiJob', 'Show-AiJob', 'Remove-AiJob', 'Invoke-AiJob', 'Invoke-AiScheduleTick', 'Test-AiCronMatch'
        'Start-AiScheduler', 'Stop-AiScheduler', 'Start-AiSchedulerLoop', 'Test-AiSchedulerRunning', 'Confirm-AiScheduler', 'Update-AiSchedulerKeepalive', 'Invoke-AiReap', 'Register-AiSchedulerAtLogon', 'Unregister-AiSchedulerAtLogon'
        'Enable-AiTimestampRelay', 'Disable-AiTimestampRelay'
        'Test-AiSilent', 'Invoke-AIAgents', 'Show-AiAgentsBanner', 'Test-AiAgents', 'Start-AiShell'
        # general-purpose verbs (src\extras.ps1): watch, top, tabs, transcript, clean, remind/notes
        'Watch-AiCommand', 'Get-AiTop', 'Show-AiTop', 'Get-AiTabInfo', 'Show-AiTab', 'Start-AiTranscript', 'Stop-AiTranscript', 'Get-AiTranscript'
        'Clear-AiState', 'Add-AiReminder', 'Add-AiNote', 'Get-AiNote', 'Enable-AiPromptNotes', 'Disable-AiPromptNotes'
    )
    AliasesToExport   = @('agents', 'agentsw', 'tabname', 'aitab', 'aipanel', 'panels', 'usage', 'aitimer', 'aicron', 'jobs', 'scheduler', 'aiagents', 'aipwsh', 'watch', 'top', 'tabs', 'remind', 'notes')
    CmdletsToExport   = @()
    VariablesToExport = @()

    PrivateData = @{
        PSData = @{
            Tags       = @('ai', 'agents', 'claude', 'codex', 'observability', 'powershell')
            ProjectUri = 'https://github.com/JamesDMulroy/aiagents'
            LicenseUri = 'https://github.com/JamesDMulroy/aiagents/blob/main/LICENSE'
        }
    }
}
