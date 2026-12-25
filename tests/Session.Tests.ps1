BeforeAll {
    $script:SavedLocalAppData = $env:LOCALAPPDATA
    $env:LOCALAPPDATA = $TestDrive
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'src/session-state.ps1')
}
AfterAll { $env:LOCALAPPDATA = $script:SavedLocalAppData }

Describe 'cross-tab session state' {
    It 'shows live sessions from all tabs and lets a later close event remove one' {
        $dir = Join-Path $TestDrive 'AIAgents/sessions'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $start = (Get-Process -Id $PID).StartTime.AddSeconds(1).ToString('o')
        $active = @{ Id='worker'; TabPid=$PID; ParentId='root'; State='working'; Provider='codex'; At=$start }
        $active | ConvertTo-Json | Set-Content (Join-Path $dir 'a.json')
        @(Get-AiSessionState).Count | Should -Be 1
        @(Get-AiSessionRows -TabPid $PID -Sessions @(Get-AiSessionState)).Count | Should -Be 1
        $active.State = 'completed'
        $active.At = (Get-Date).ToString('o')
        $active | ConvertTo-Json | Set-Content (Join-Path $dir 'b.json')
        @(Get-AiSessionState).Count | Should -Be 0
    }
    It 'places a subagent immediately after its orchestrator regardless of event order' {
        $child = [pscustomobject]@{Id='child';ParentId='root';TabPid=$PID;Provider='codex';Name='worker';State='working';At=(Get-Date).AddMinutes(-2)}
        $parent = [pscustomobject]@{Id='root';ParentId=$null;TabPid=$PID;Provider='codex';Name='orchestrator';State='working';At=(Get-Date)}
        $rows = Get-AiSessionRows -TabPid $PID -Sessions @($child,$parent)
        $rows.Count | Should -Be 2
        $rows[0][0].SessionId | Should -Be 'root'
        $rows[1][0].SessionId | Should -Be 'child'
        $rows[1][0].Depth | Should -Be 1
    }
}
