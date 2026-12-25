"""Use disposable helpers to exercise the optional watch cleanup command."""

import os
from pathlib import Path
import shutil
import subprocess

import pytest


ROOT = Path(__file__).resolve().parents[1]
PWSH = shutil.which("pwsh")
HIDDEN = getattr(subprocess, "CREATE_NO_WINDOW", 0)
pytestmark = pytest.mark.skipif(not PWSH, reason="PowerShell 7 required")


@pytest.fixture
def watch(tmp_path):
    watch_script = tmp_path / "watch.ps1"
    watch_script.write_text("'{}'\n", encoding="utf-8")
    events = tmp_path / "events"
    scratch = tmp_path / "temp"
    scratch.mkdir()
    options = {
        "env": {**os.environ, "TMPDIR": str(scratch), "TEMP": str(scratch), "TMP": str(scratch),
                "DOTNET_EnableDiagnostics": "0"},
        "creationflags": HIDDEN,
        "capture_output": True,
        "text": True,
        "timeout": 45,
    }
    command = [
        PWSH, "-NoProfile", "-NonInteractive", "-File", str(ROOT / "bin/watch-loop.ps1"),
        "-WatchScript", str(watch_script), "-Queue", "fixture", "-LogFile", str(tmp_path / "watch.log"),
        "-EventFile", str(events), "-MaxCycles", "1",
    ]
    return command, options, events, scratch


def test_cleanup_keeps_literal_arguments_and_last_diagnostic(tmp_path, watch):
    command, options, events, scratch = watch
    script = tmp_path / "cleanup helper.ps1"
    settings = tmp_path / "operator's cleanup settings.json"
    script.write_text(
        "if ($args.Count -ne 8 -or $args[1] -cne $env:FIXTURE_SETTINGS) { exit 77 }\n"
        "[Console]::WriteLine('stdout-first')\n"
        "[Console]::Error.WriteLine('final diagnostic')\n"
        "exit 4\n", encoding="utf-8",
    )
    options["env"]["FIXTURE_SETTINGS"] = str(settings)
    result = subprocess.run(command + [
        "-CleanupScript", str(script), "-CleanupSettings", str(settings), "-PauseSeconds", "20",
    ], **options)
    assert result.returncode == 0, result.stderr
    assert "cleanup: final diagnostic (exit=4)" in events.read_text(encoding="utf-8")
    assert not list(scratch.iterdir())


def test_cleanup_timeout_reaps_owned_parent_and_child(tmp_path, watch):
    command, options, events, scratch = watch
    receipt = tmp_path / "identities"
    script = tmp_path / "cleanup.ps1"
    script.write_text(
        "$ErrorActionPreference='Stop'\n"
        "$info = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)\n"
        "$info.UseShellExecute=$false; $info.CreateNoWindow=$true\n"
        "foreach ($arg in '-NoProfile','-NonInteractive','-Command','Start-Sleep -Seconds 55') "
        "{ $info.ArgumentList.Add($arg) }\n"
        "$child = [Diagnostics.Process]::Start($info)\n"
        "$parent = Get-Process -Id $PID\n"
        "@($parent,$child) | ForEach-Object { \"$(($_).Id) $($_.StartTime.ToFileTimeUtc())\" } "
        "| Set-Content -LiteralPath $env:FIXTURE_RECEIPT\n"
        "Start-Sleep -Seconds 55\n",
        encoding="utf-8",
    )
    options["env"]["FIXTURE_RECEIPT"] = str(receipt)
    probe = tmp_path / "verify.ps1"
    probe.write_text(
        "foreach ($line in Get-Content -LiteralPath $env:FIXTURE_RECEIPT) {\n"
        "  $idText, $created = $line -split ' ', 2\n"
        "  $p = Get-Process -Id ([int]$idText) -ErrorAction SilentlyContinue\n"
        "  if ($p) { $null = $p.Handle }\n"
        "  if ($p -and !$p.HasExited -and [string]$p.StartTime.ToFileTimeUtc() -ceq $created) {\n"
        "     $p.Kill(); $null = $p.WaitForExit(5000); Write-Output $idText\n"
        "  }\n"
        "}\n",
        encoding="utf-8",
    )
    timeout = 16 if os.name == "nt" else 8
    try:
        result = subprocess.run(command + [
            "-CleanupScript", str(script), "-CleanupSettings", "fixture", "-PauseSeconds", str(timeout),
        ], **options)
    finally:
        if receipt.is_file():
            live = subprocess.run([PWSH, "-NoProfile", "-NonInteractive", "-File", str(probe)], **options)
    assert result.returncode == 0, result.stderr
    assert receipt.is_file(), (result.stderr, events.read_text(encoding="utf-8"))
    assert len(receipt.read_text(encoding="utf-8").splitlines()) == 2
    assert live.returncode == 0 and not live.stdout.strip(), (live.stdout, live.stderr)
    assert f"cleanup: timed out after {timeout} seconds" in events.read_text(encoding="utf-8")
    assert not list(scratch.iterdir())
