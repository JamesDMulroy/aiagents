"""Live cross-process checks for the queue repository lease seam."""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

import pytest


ROOT = Path(__file__).resolve().parents[1]
QUEUE_PS1 = ROOT / "bin" / "queue.ps1"
LEASE_PS1 = ROOT / "bin" / "repository-lease.ps1"
FLEET_LOCK_PY = ROOT / "bin" / "fleet-lock.py"


def _hidden_options() -> dict:
    options = {"stdin": subprocess.DEVNULL, "stdout": subprocess.PIPE,
               "stderr": subprocess.PIPE, "text": True}
    if os.name == "nt":
        options["creationflags"] = subprocess.CREATE_NO_WINDOW
    return options


def _git(cwd: Path, *args: str) -> None:
    result = subprocess.run([shutil.which("git") or "git", *args], cwd=cwd,
                            timeout=30, **_hidden_options())
    assert result.returncode == 0, result.stderr


def _seam_source() -> str:
    queue_path = QUEUE_PS1.as_posix().replace("'", "''")
    return "\n".join([
        f"$tokens = $null; $parseErrors = $null; $ast = [System.Management.Automation.Language.Parser]::ParseFile('{queue_path}', [ref]$tokens, [ref]$parseErrors)",
        "if ($parseErrors.Count) { throw ($parseErrors | Out-String) }",
        "$seamAst = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-QueueRepositoryClaim' }, $true)",
        "if ($null -eq $seamAst) { throw 'Invoke-QueueRepositoryClaim AST not found' }",
        "Invoke-Expression $seamAst.Extent.Text",
    ])


def _powershell(repo: Path, piece: dict, producer: str, timeout: int = 30):
    pwsh = shutil.which("pwsh") or shutil.which("pwsh.exe")
    assert pwsh, "PowerShell 7 executable is required for repository lease tests"
    payload = json.dumps(piece, separators=(",", ":"))
    escaped_payload = payload.replace("'", "''")
    script = "\n".join([
        "$ErrorActionPreference = 'Stop'",
        f". '{LEASE_PS1.as_posix()}'",
        _seam_source(),
        f"$piece = '{escaped_payload}' | ConvertFrom-Json -AsHashtable",
        f"$result = Invoke-QueueRepositoryClaim -Piece $piece -Slot 'live-test' -Producer {{ {producer} }}",
        "@{ result = $result; piece = $piece } | ConvertTo-Json -Compress -Depth 8",
    ])
    return subprocess.run([pwsh, "-NoLogo", "-NoProfile", "-NonInteractive",
                           "-Command", script], cwd=repo, timeout=timeout,
                          **_hidden_options())


def _piece(repo: Path) -> dict:
    return {"id": "live-piece", "dir": str(repo), "attempts": 2,
            "history": [{"to": "worker", "model": "model", "attempt": 1}],
            "notes": ["preserve me"]}


def _start_lock_holder(lock_path: Path, ready_path: Path, timeout: int = 30):
    code = r"""
import importlib.util, pathlib, sys
spec=importlib.util.spec_from_file_location('fleet_lock', sys.argv[1])
module=importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
with module.fleet_lock(sys.argv[2]) as acquired:
    if acquired:
        pathlib.Path(sys.argv[3]).write_text('ready', encoding='utf-8')
    else:
        raise SystemExit('lock was not acquired')
    if acquired:
        sys.stdin.readline()
"""
    process = subprocess.Popen([sys.executable, "-u", "-c", code,
                                str(FLEET_LOCK_PY), str(lock_path), str(ready_path)],
                               stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                               stderr=subprocess.PIPE, text=True,
                               **({"creationflags": subprocess.CREATE_NO_WINDOW}
                                  if os.name == "nt" else {}))
    try:
        deadline = time.monotonic() + timeout
        while not ready_path.exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.05)
        assert ready_path.exists() and process.poll() is None, "lock-holder ready handshake failed"
    except BaseException:
        process.kill()
        process.communicate(timeout=10)
        raise
    return process


def _release(process):
    if process.poll() is None:
        process.stdin.write("release\n")
        process.stdin.flush()
    try:
        process.communicate(timeout=10)
    except subprocess.TimeoutExpired:
        process.kill()
        process.communicate(timeout=10)


def test_fleet_lock_contention_preserves_piece_then_allows_same_piece(tmp_path):
    repo = tmp_path / "repo"
    repo.mkdir()
    _git(repo, "init", "--quiet")
    lock_path = repo / ".git" / "aiagents-publication.lock"
    piece = _piece(repo)
    original = json.loads(json.dumps(piece))
    marker = tmp_path / "producer-called"
    holder = _start_lock_holder(lock_path, tmp_path / "holder-ready")
    try:
        busy = _powershell(repo, piece, f"Set-Content -LiteralPath '{marker}' 'called'; @{{status='ran'}}")
        assert busy.returncode == 0, busy.stderr
        result = json.loads(busy.stdout)
        assert result["result"]["status"] == "busy"
        assert result["result"]["reason"] == "repository-busy"
        assert not marker.exists()
        assert result["piece"] == original
    finally:
        _release(holder)

    retried = _powershell(repo, piece, f"Set-Content -LiteralPath '{marker}' 'called'; @{{status='ran'}}")
    assert retried.returncode == 0, retried.stderr
    retry_result = json.loads(retried.stdout)
    assert retry_result["result"]["status"] == "ran"
    assert retry_result["piece"] == original
    assert marker.read_text(encoding="utf-8").strip() == "called"


def test_throw_releases_lease_while_hook_process_remains_alive(tmp_path):
    repo = tmp_path / "repo"
    repo.mkdir()
    _git(repo, "init", "--quiet")
    lock_path = repo / ".git" / "aiagents-publication.lock"
    marker = tmp_path / "producer-entered"
    alive = tmp_path / "process-alive"
    piece = _piece(repo)
    script = "\n".join([
        "$ErrorActionPreference = 'Stop'",
        f". '{LEASE_PS1.as_posix()}'",
        _seam_source(),
        f"$piece = '{json.dumps(piece, separators=(',', ':'))}' | ConvertFrom-Json -AsHashtable",
        f"try {{ Invoke-QueueRepositoryClaim -Piece $piece -Slot 'live-test' -Producer {{ Set-Content '{marker}' 'entered'; throw 'producer failure' }} | Out-Null }} catch {{ }}",
        f"Set-Content '{alive}' ($piece | ConvertTo-Json -Compress -Depth 8)",
        "[Console]::In.ReadLine() | Out-Null",
    ])
    pwsh = shutil.which("pwsh") or shutil.which("pwsh.exe")
    assert pwsh, "PowerShell 7 executable is required for repository lease tests"
    process = subprocess.Popen([pwsh, "-NoLogo", "-NoProfile", "-NonInteractive",
                                "-Command", script], cwd=repo, stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               text=True,
                               **({"creationflags": subprocess.CREATE_NO_WINDOW}
                                  if os.name == "nt" else {}))
    try:
        deadline = time.monotonic() + 30
        while not alive.exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.05)
        assert process.poll() is None, "PowerShell hook exited before holding-open handshake"
        assert marker.exists() and alive.exists()
        assert json.loads(alive.read_text(encoding="utf-8")) == piece
        spec = importlib.util.spec_from_file_location("fleet_lock_live_test", FLEET_LOCK_PY)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with module.fleet_lock(lock_path) as acquired:
            assert acquired, "lease was not released when producer threw"
        assert process.poll() is None, "PowerShell exited before lock acquisition check"
    finally:
        if process.poll() is None:
            process.stdin.write("stop\n")
            process.stdin.flush()
        try:
            process.communicate(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate(timeout=10)
