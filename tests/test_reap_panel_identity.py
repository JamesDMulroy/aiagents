"""Exercise the real panel reaper with simulated process identities."""

import os
from pathlib import Path
import shutil
import subprocess

import pytest


SCHEDULER = Path(__file__).resolve().parents[1] / "src/scheduler.ps1"
PWSH = shutil.which("pwsh")


@pytest.mark.skipif(PWSH is None, reason="PowerShell 7 required")
def test_reap_requests_exit_only_for_the_registered_panel_generation(tmp_path):
    panels = tmp_path / "AIAgents" / "panels"
    panels.mkdir(parents=True)
    fixture = tmp_path / "fixture.ps1"
    fixture.write_text(r"""
$ErrorActionPreference = 'Stop'
$ast = [Management.Automation.Language.Parser]::ParseFile($args[0], [ref]$null, [ref]$null)
$fn = $ast.Find({
    param($n)
    $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-AiReap'
}, $true)
. ([scriptblock]::Create($fn.Extent.Text))
$stamp = [DateTime]::new(2026, 12, 23, 1, 0, 0, [DateTimeKind]::Utc)
$id = [string]$stamp.ToFileTimeUtc()
function Get-CimInstance {
    param($ClassName)
    foreach ($tab in 101, 102, 103, 104) {
        [pscustomobject]@{
            Name = 'pwsh.exe'; ProcessId = $tab + 200; CreationDate = $stamp
            CommandLine = "AIAgents\panes\tab-$tab-panel.ps1"
        }
    }
    # Tab 104 is still live and predates its panel.
    [pscustomobject]@{Name='pwsh.exe'; ProcessId=104; CommandLine='user session'; CreationDate=$stamp.AddSeconds(-1)}
}
function _ai-json-read {
    param($Path)
    $tab = [int][IO.Path]::GetFileNameWithoutExtension($Path)
    $record = @{PanelPid = $tab + 200; TabPid = $tab}
    if ($tab -ne 102) { $record.PanelStartFileTimeUtc = $id }
    $record
}
function Get-Process {
    param($Id, $ErrorAction)
    if ($Id -eq 303) { [pscustomobject]@{StartTime=$stamp.AddMinutes(1)} }
    else { [pscustomobject]@{StartTime=$stamp} }
}
function _ai-sched-log { param($Text) }
function _ai-orphan-helpers {}
function Get-AiJob { 'fixture keeps the scheduler running' }
$null = Invoke-AiReap
$files = @(Get-ChildItem -LiteralPath $args[1] -File | Select-Object -ExpandProperty Name)
if ($files.Count -ne 1 -or $files[0] -cne "101.301.$id.stop") {
    throw "Expected one identity-bound request, got: $files"
}
if (@($script:AiReapUnverifiedPanels).Count -ne 2 -or
    302 -notin $script:AiReapUnverifiedPanels -or 303 -notin $script:AiReapUnverifiedPanels) {
    throw 'Legacy and recycled panel registrations must be reported.'
}
""", encoding="utf-8")
    result = subprocess.run(
        [PWSH, "-NoProfile", "-NonInteractive", "-File", str(fixture), str(SCHEDULER), str(panels)],
        env={**os.environ, "LOCALAPPDATA": str(tmp_path)},
        capture_output=True, text=True, timeout=45,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    assert result.returncode == 0, result.stdout + result.stderr


@pytest.mark.skipif(PWSH is None, reason="PowerShell 7 required")
def test_panel_consumes_its_own_launch_request(tmp_path):
    panels = tmp_path / "panels"
    panels.mkdir()
    fixture = tmp_path / "consumer.ps1"
    fixture.write_text(r"""
$ErrorActionPreference = 'Stop'
$ast = [Management.Automation.Language.Parser]::ParseFile($args[0], [ref]$null, [ref]$null)
$fn = $ast.Find({
    param($n)
    $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Show-AiPanel'
}, $true)
$definition = Join-Path $PSScriptRoot 'panel-function.ps1'
Set-Content -LiteralPath $definition -Value $fn.Extent.Text
. $definition
$script:AiPanelRegDir = $args[1]
$script:AiPaneDir = $PSScriptRoot
$stamp = [DateTime]::new(2026, 12, 23, 1, 0, 0, [DateTimeKind]::Utc)
function Get-Process {
    param($Id, $ErrorAction)
    [pscustomobject]@{StartTime=$stamp}
}
function _ai-json-write {
    param($Path, $Data)
    if ($Data.PanelStartFileTimeUtc -cne [string]$stamp.ToFileTimeUtc()) {
        throw 'Panel registration is missing its launch identity.'
    }
    $Data | ConvertTo-Json -Compress | Set-Content -LiteralPath $Path
    $stop = Join-Path $script:AiPanelRegDir "101.$PID.$($Data.PanelStartFileTimeUtc).stop"
    Set-Content -LiteralPath $stop -Value stop
    Set-Content -LiteralPath (Join-Path $script:AiPanelRegDir "101.$PID.42.stop") -Value stop
}
function _ai-json-read { param($Path) Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json }
function _ai-src-newest { param($Dir) [datetime]::UtcNow }
function _ai-panel-frame { throw 'The current launch request should be handled before rendering.' }
Show-AiPanel -TabPid 101 -ExitWithTab
throw 'The current launch request should cause a clean exit.'
""", encoding="utf-8")
    result = subprocess.run(
        [PWSH, "-NoProfile", "-NonInteractive", "-File", str(fixture),
         str(SCHEDULER.with_name("tab.ps1")), str(panels)],
        capture_output=True, text=True, timeout=45,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    assert result.returncode == 0, result.stdout + result.stderr
    remaining, = panels.iterdir()
    assert remaining.name.endswith(".42.stop")
