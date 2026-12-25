"""Retrying a gate attempt with no footer starts fresh."""
import json
import os
import pathlib
import shutil
import subprocess

import pytest


ROOT = pathlib.Path(__file__).resolve().parents[1]
PWSH = shutil.which("pwsh.exe") or shutil.which("pwsh") or "C:/Program Files/PowerShell/7/pwsh.exe"


def invoke(tmp_path, history, seed=None):
    log_paths = []
    for index, content in enumerate(history):
        log = tmp_path / f"history-{index}.log"
        log.write_text(content, encoding="utf-8")
        log_paths.append({"to": "cj", "rc": 1, "log": str(log)})

    piece = {"id": "example", "history": log_paths}
    if seed is not None:
        seed_log = tmp_path / "seed.log"
        seed_log.write_text(seed, encoding="utf-8")
        piece["resumeFrom"] = {"to": "cj", "rc": 1, "log": str(seed_log)}
    (tmp_path / "piece.json").write_text(json.dumps(piece), encoding="utf-8")
    script = tmp_path / "invoke.ps1"
    script.write_text(
        """$ErrorActionPreference='Stop'
$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($env:QUEUE_SOURCE,[ref]$tokens,[ref]$errors)
$f=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-PieceResumeSession'},$true)
if(-not $f){throw 'Missing function Get-PieceResumeSession'}
Invoke-Expression $f.Extent.Text
$p=Get-Content -Raw (Join-Path $PSScriptRoot 'piece.json')|ConvertFrom-Json -AsHashtable
try { $result=Get-PieceResumeSession $p @{to='cj'}; if($null -eq $result){'FRESH'}else{$result} }
catch { 'ERROR: ' + $_.Exception.Message }
""",
        encoding="utf-8",
    )
    env = dict(os.environ, QUEUE_SOURCE=str(ROOT / "bin" / "queue.ps1"))
    run = subprocess.run(
        [PWSH, "-NoProfile", "-NonInteractive", "-File", str(script)],
        capture_output=True,
        text=True,
        env=env,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )
    assert run.returncode == 0, run.stdout + run.stderr
    return run.stdout.strip()


def test_no_footer_starts_fresh(tmp_path):
    assert invoke(tmp_path, ["ledger is locked by another process"]) == "FRESH"


def test_invalid_footer_still_throws(tmp_path):
    output = invoke(
        tmp_path,
        ["piece: to=cj model=m steps=1 tokens=1k secs=1 result=fail session=not-a-guid"],
    )
    assert output.startswith("ERROR: ")
    assert "footer is missing or invalid" in output


def test_no_footer_retries_older_session(tmp_path):
    session = "11111111-1111-4111-8111-111111111111"
    assert invoke(tmp_path, [f"piece: to=cj model=m steps=1 tokens=1k secs=1 result=fail session={session}", "no footer"]) == session


def test_interrupted_worker_still_throws(tmp_path):
    output = invoke(tmp_path, ["worker interrupted without a gate footer"])
    assert output.startswith("ERROR: ")
    assert "footer is missing or invalid" in output


def test_seed_without_footer_still_throws(tmp_path):
    output = invoke(tmp_path, [], seed="no footer in the seed log")
    assert output.startswith("ERROR: ")
    assert "footer is missing or invalid" in output
