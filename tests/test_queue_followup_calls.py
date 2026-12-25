"""Behavioral checks for queue follow-up process call sites.

The tests parse the production script and execute only the selected AST block in
an isolated PowerShell process. Queue state, event writing, and process launch
are local stubs; no queue command or live spool is invoked.
"""
import json
import base64
import shutil
import subprocess
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
QUEUE_SCRIPT = ROOT / "bin" / "queue.ps1"


def run_call_site(tmp_path, marker, site, fail=False):
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("PowerShell 7 is required for the isolated AST harness")

    log = tmp_path / ("onlow.log" if site == "onlow" else "production.log")
    original = b"production evidence\r\n\x00tail"
    log.write_bytes(original)
    if site == "qc":
        done = tmp_path / "done"
        done.mkdir()
        (done / "isolated-piece.json").write_text(
            json.dumps({"id": "isolated-piece"}), encoding="utf-8"
        )
    request = tmp_path / "request.json"
    request.write_text(json.dumps({
        "source": str(QUEUE_SCRIPT), "marker": marker, "site": site,
        "directory": str(tmp_path), "log": str(log), "fail": fail,
    }), encoding="utf-8")
    harness = tmp_path / "isolated-callsite.ps1"
    harness.write_text(r'''
$ErrorActionPreference = 'Stop'
$r = [IO.File]::ReadAllText($args[0]) | ConvertFrom-Json
$tokens = $null; $parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($r.source, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$matches = @($ast.FindAll({ param($n)
    $n -is [Management.Automation.Language.IfStatementAst] -and $n.Extent.Text.Contains($r.marker)
}, $true) | Sort-Object { $_.Extent.Text.Length })
if (-not $matches.Count) { throw "AST call site not found: $($r.marker)" }
$block = $matches[0].Extent.Text
$blockPath = Join-Path $r.directory 'extracted-callsite.ps1'
[IO.File]::WriteAllText($blockPath, $block, [Text.UTF8Encoding]::new($false))
$calls = [Collections.Generic.List[object]]::new()
$event = $null
function Invoke-QueueGateProcess {
    param([string]$Executable, [string[]]$Arguments, [string]$Directory, [string]$Log, [switch]$Append)
    $script:calls.Add(@{ executable=$Executable; arguments=@($Arguments); directory=$Directory; log=$Log; append=[bool]$Append })
    $bytes = [Text.Encoding]::UTF8.GetBytes("follow-up output`r`n")
    $stream = [IO.File]::Open($Log, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::Read)
    try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    if ($r.fail) { throw 'synthetic process-start failure' }
    return 9
}
function Write-QueueEvent { param([hashtable]$Data) $script:event = $Data }
# The legacy external command is a harmless local stub so a red test cannot
# launch the worker, qc tick, or any real follow-up command.
function pwsh {
    param([Parameter(ValueFromRemainingArguments=$true)][object[]]$Rest)
    $script:legacy = @($Rest)
    $global:LASTEXITCODE = 9
    [Console]::Error.WriteLine('stubbed follow-up diagnostic')
}
$Q = $r.directory
$log = $r.log
$env:QUEUE_DIR = 'original-queue-dir'
switch ($r.site) {
  'onpass' {
    $rc = 0; $claimed = @{ dir=$r.directory; onPass='synthetic follow-up' }
    $sessionClaim = @{ status='invoked' }
    . $blockPath
    $result = @{ rc=$rc; calls=@($calls); legacy=@($legacy); log=[Convert]::ToBase64String([IO.File]::ReadAllBytes($log)) }
  }
  'qc' {
    $rc = 0; $claimed = @{ id='isolated-piece' }
    . $blockPath
    $result = @{ rc=$rc; calls=@($calls); legacy=@($legacy); log=[Convert]::ToBase64String([IO.File]::ReadAllBytes($log)) }
  }
}
$result | ConvertTo-Json -Compress -Depth 6
''', encoding="utf-8")
    completed = subprocess.run(
        [pwsh, "-NoProfile", "-NonInteractive", "-File", str(harness), str(request)],
        capture_output=True, text=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        check=False,
    )
    assert completed.returncode == 0, (completed.stdout, completed.stderr)
    result = json.loads(completed.stdout.strip().splitlines()[-1])
    return result, original


def assert_gate_call_and_log(result, original):
    assert result["calls"], "production call site bypassed Invoke-QueueGateProcess"
    call = result["calls"][0]
    assert call["append"] is True
    assert "-NoProfile" in call["arguments"]
    assert "-NonInteractive" in call["arguments"]
    assert base64.b64decode(result["log"]).startswith(original + b"follow-up output\r\n")


def test_onpass_uses_gate_append_and_marks_nonzero_followup_failed(tmp_path):
    result, original = run_call_site(
        tmp_path, "$claimed.onPass", "onpass"
    )
    assert_gate_call_and_log(result, original)
    assert result["rc"] == 1


def test_inline_qc_uses_gate_append_and_records_process_failure(tmp_path):
    result, original = run_call_site(tmp_path, "qc-tick.ps1", "qc", fail=True)
    assert_gate_call_and_log(result, original)
    assert b"qc error:" in base64.b64decode(result["log"])
