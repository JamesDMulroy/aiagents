"""Queue integration contract for account/session lease contention.

The current queue.ps1 has no separable session-aware invocation hook: its
``work`` branch claims a pending file inline and calls ``Invoke-Piece`` inline.
The implementation seam expected here is ``Invoke-QueueSessionClaim`` in
bin/queue.ps1, accepting Piece, Slot, resolved Account and SessionId, and a
Producer scriptblock. The work branch must call this function. Tests extract
the actual function and run it against the published lease primitive without
entering the live queue loop or touching a spool.
"""

import json
import shutil
import subprocess
import time
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
QUEUE = ROOT / "bin" / "queue.ps1"
LEASE = ROOT / "bin" / "session-lease.ps1"
HOOK = "Invoke-QueueSessionClaim"


def _powershell():
    exe = shutil.which("pwsh") or shutil.which("pwsh.exe")
    assert exe, "PowerShell 7 is required to execute the isolated queue function"
    return exe


def _run_hidden(args, tmp_path, stdout_path, stderr_path):
    out = stdout_path.open("w", encoding="utf-8")
    err = stderr_path.open("w", encoding="utf-8")
    try:
        process = subprocess.Popen(
            args,
            cwd=tmp_path,
            stdin=subprocess.DEVNULL,
            stdout=out,
            stderr=err,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except BaseException:
        out.close()
        err.close()
        raise
    process._queue_test_streams = (out, err)
    return process


def _finish_owned(process, stop_file=None):
    if stop_file is not None:
        stop_file.write_text("stop", encoding="utf-8")
    try:
        process.wait(timeout=10)
    except subprocess.TimeoutExpired:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    finally:
        for stream in getattr(process, "_queue_test_streams", ()):
            stream.close()


@pytest.fixture
def lease_holder(tmp_path):
    """Own a real mutex from a distinct process until the test releases it."""
    account, sid = "holder-account", "holder-session"
    ready = tmp_path / "holder.ready"
    stop = tmp_path / "holder.stop"
    script = tmp_path / "hold_session_lease.ps1"
    script.write_text(
        r"""
$ErrorActionPreference = 'Stop'
. ([IO.Path]::GetFullPath($args[0]))
$lease = Enter-SessionLease -Account $args[1] -SessionId $args[2]
if (-not $lease) { throw 'holder could not acquire requested lease' }
[IO.File]::WriteAllText($args[3], 'ready')
try { while (-not [IO.File]::Exists($args[4])) { Start-Sleep -Milliseconds 20 } }
finally { Exit-SessionLease -Lease $lease }
""",
        encoding="utf-8",
    )
    log = tmp_path / "holder.stdout.log"
    err = tmp_path / "holder.stderr.log"
    process = _run_hidden(
        [_powershell(), "-NoProfile", "-NonInteractive", "-File", str(script), str(LEASE), account, sid, str(ready), str(stop)],
        tmp_path,
        log,
        err,
    )
    try:
        deadline = time.monotonic() + 10
        while not ready.exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        if not ready.exists():
            raise AssertionError(
                f"lease holder did not become ready (exit={process.poll()}): "
                f"{log.read_text(errors='replace')} {err.read_text(errors='replace')}"
            )
        yield account, sid
    finally:
        _finish_owned(process, stop)


def _invoke(tmp_path, account, sid, producer_body):
    """Execute the extracted production hook and retain it for a live probe."""
    script = tmp_path / "invoke_queue_claim.ps1"
    result_file = tmp_path / "invocation.json"
    stop_file = tmp_path / "invocation.stop"
    marker = tmp_path / "producer.json"
    script.write_text(
        r"""
$ErrorActionPreference = 'Stop'
$queuePath = [IO.Path]::GetFullPath($args[0]); $leasePath = [IO.Path]::GetFullPath($args[1])
$account = $args[2]; $sid = $args[3]; $markerPath = $args[4]; $resultPath = $args[5]
$stopPath = $args[6]; $producerBody = $args[7]
$tokens = $null; $parseErrors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($queuePath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors | Out-String) }
$definition = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-QueueSessionClaim' }, $true)
if (-not $definition) { throw 'queue.ps1 has no Invoke-QueueSessionClaim extraction seam' }
. $leasePath
Invoke-Expression $definition.Extent.Text
$piece = @{ id = 'case-piece'; itemId = 'case-item'; resolvedAccount = $account; resolvedSessionId = $sid }
$slot = 'owned-slot-42'
$producer = {
    param($claimedPiece)
    [ordered]@{ piece = $claimedPiece.id; itemId = $claimedPiece.itemId; account = $claimedPiece.resolvedAccount; sessionId = $claimedPiece.resolvedSessionId; slot = $slot } |
        ConvertTo-Json -Compress | Set-Content -LiteralPath $markerPath -Encoding utf8
    if ($producerBody -eq 'throw') { throw 'producer failure for regression case' }
    0
}
try { $result = Invoke-QueueSessionClaim -Piece $piece -Slot $slot -Account $account -SessionId $sid -Producer $producer }
catch { $result = @{ status = 'invoked'; producerError = $_.Exception.Message; slot = $slot } }
[ordered]@{ result = $result; piece = $piece; slot = $slot } | ConvertTo-Json -Depth 5 -Compress |
    Set-Content -LiteralPath $resultPath -Encoding utf8
# Stay alive while Python runs a separate-process lease probe. Process-exit
# cleanup therefore cannot hide a missing finally release in the queue hook.
while (-not [IO.File]::Exists($stopPath)) { Start-Sleep -Milliseconds 20 }
""",
        encoding="utf-8",
    )
    stdout = tmp_path / "invocation.stdout.log"
    stderr = tmp_path / "invocation.stderr.log"
    process = _run_hidden(
        [_powershell(), "-NoProfile", "-NonInteractive", "-File", str(script), str(QUEUE), str(LEASE), account, sid, str(marker), str(result_file), str(stop_file), producer_body],
        tmp_path,
        stdout,
        stderr,
    )
    try:
        deadline = time.monotonic() + 10
        while not result_file.exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        if not result_file.exists():
            diagnostic = f"{stdout.read_text(errors='replace')} {stderr.read_text(errors='replace')}"
            raise AssertionError(f"isolated queue invocation did not report an outcome: {diagnostic}")
        # The file appears before its text is written; wait for whole JSON.
        while True:
            try:
                result = json.loads(result_file.read_text(encoding="utf-8-sig"))
                break
            except (json.JSONDecodeError, OSError):
                if time.monotonic() >= deadline:
                    raise
                time.sleep(0.02)
        return process, stop_file, result, marker, stdout, stderr
    except BaseException:
        _finish_owned(process, stop_file)
        raise


def _probe_lease(tmp_path, account, sid):
    script = tmp_path / "probe_session_lease.ps1"
    script.write_text(
        "param($LeasePath,$Account,$SessionId); . $LeasePath; "
        "$lease=Enter-SessionLease -Account $Account -SessionId $SessionId; "
        "if (-not $lease) { exit 1 }; Exit-SessionLease -Lease $lease",
        encoding="utf-8",
    )
    out = tmp_path / "probe.stdout.log"
    err = tmp_path / "probe.stderr.log"
    process = _run_hidden(
        [_powershell(), "-NoProfile", "-NonInteractive", "-File", str(script), str(LEASE), account, sid],
        tmp_path,
        out,
        err,
    )
    try:
        code = process.wait(timeout=10)
        return code == 0, out.read_text(errors="replace"), err.read_text(errors="replace")
    finally:
        _finish_owned(process)


def test_work_branch_calls_the_extracted_session_claim_hook(tmp_path):
    script = tmp_path / "assert_work_branch.ps1"
    script.write_text(
        r"""
$ErrorActionPreference = 'Stop'
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile([IO.Path]::GetFullPath($args[0]), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
$switches = @($ast.FindAll({ param($node)
    $node -is [Management.Automation.Language.SwitchStatementAst] -and
    $node.Condition.Extent.Text -match '^\s*\(?\s*\$Command\s*\)?\s*$' -and
    $node.Parent -eq $ast.EndBlock
}, $false))
if ($switches.Count -ne 1) { throw 'expected exactly one top-level switch on $Command' }
$switch = $switches[0]
$work = @($switch.Clauses | Where-Object { $_.Item1.Extent.Text.Trim([char]39) -eq 'work' }) | Select-Object -First 1
if (-not $work) { throw 'queue command switch has no work branch' }
$call = $work.Item2.Find({ param($node) $node -is [Management.Automation.Language.CommandAst] -and $node.GetCommandName() -eq 'Invoke-QueueSessionClaim' }, $true)
if (-not $call) { throw 'work branch does not invoke Invoke-QueueSessionClaim' }
""",
        encoding="utf-8",
    )
    completed = subprocess.run(
        [_powershell(), "-NoProfile", "-NonInteractive", "-File", str(script), str(QUEUE)],
        cwd=tmp_path,
        capture_output=True,
        text=True,
        encoding="utf-8",
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        check=False,
    )
    assert completed.returncode == 0, (completed.stdout, completed.stderr)


def test_same_account_and_sid_busy_defers_without_invoking_or_losing_piece(tmp_path, lease_holder):
    account, sid = lease_holder
    process, stop, result, marker, stdout, stderr = _invoke(tmp_path, account, sid, "success")
    try:
        assert result["result"]["status"] == "busy"
        assert not marker.exists(), "busy session must not invoke the producer"
        assert result["piece"]["id"] == "case-piece"
        assert result["piece"]["itemId"] == "case-item"
        assert result["result"]["slot"] == "owned-slot-42"
    finally:
        _finish_owned(process, stop)


def test_distinct_sid_proceeds_and_preserves_resolved_identity_and_slot(tmp_path, lease_holder):
    account, _ = lease_holder
    sid = "different-session"
    process, stop, result, marker, stdout, stderr = _invoke(tmp_path, account, sid, "success")
    try:
        assert result["result"]["status"] == "invoked"
        produced = json.loads(marker.read_text(encoding="utf-8-sig"))
        assert produced == {
            "piece": "case-piece", "itemId": "case-item", "account": account,
            "sessionId": sid, "slot": "owned-slot-42",
        }
        assert result["piece"]["resolvedAccount"] == account
        assert result["piece"]["resolvedSessionId"] == sid
        assert result["slot"] == "owned-slot-42"
    finally:
        _finish_owned(process, stop)


@pytest.mark.parametrize("producer_body", ["success", "throw"])
def test_lease_is_released_after_producer_success_or_failure(tmp_path, producer_body):
    account = "release-account-" + tmp_path.name
    sid = "release-session-" + producer_body
    process, stop, result, marker, stdout, stderr = _invoke(tmp_path, account, sid, producer_body)
    try:
        assert result["result"]["status"] == "invoked"
        if producer_body == "throw":
            assert "failure" in result["result"].get("producerError", "")
        assert marker.exists()
        available, probe_out, probe_err = _probe_lease(tmp_path, account, sid)
        assert available, (probe_out, probe_err, stdout.read_text(errors="replace"), stderr.read_text(errors="replace"))
    finally:
        _finish_owned(process, stop)
