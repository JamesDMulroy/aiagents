"""Cross-process session mutex lease contract; covers: 0.P19."""

import base64
import shutil
import subprocess
import time
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "bin" / "session-lease.ps1"


@pytest.fixture
def pwsh():
    executable = shutil.which("pwsh")
    assert executable, "pwsh must be available on the gate PATH"
    return executable


def ps_quote(value):
    return "'" + str(value).replace("'", "''") + "'"


def encoded_command(source):
    return base64.b64encode(source.encode("utf-16le")).decode("ascii")


def load_prefix():
    return "$ErrorActionPreference = 'Stop'\n. " + ps_quote(SCRIPT) + "\n"


def run_once(pwsh, account, session_id):
    source = load_prefix() + f"""
$lease = Enter-SessionLease -Account {ps_quote(account)} -SessionId {ps_quote(session_id)}
if ($null -eq $lease) {{ [Console]::Out.WriteLine('BUSY'); exit 0 }}
if ($lease -isnot [System.Threading.Mutex]) {{ throw 'lease was not a Mutex' }}
Exit-SessionLease -Lease $lease
[Console]::Out.WriteLine('ACQUIRED')
"""
    return subprocess.run(
        [pwsh, "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded_command(source)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        check=False,
        timeout=20,
    )


def start_holder(pwsh, account, session_id, receipt):
    source = load_prefix() + f"""
$lease = Enter-SessionLease -Account {ps_quote(account)} -SessionId {ps_quote(session_id)}
if ($null -eq $lease) {{ [System.IO.File]::WriteAllText({ps_quote(receipt)}, 'BUSY'); exit 2 }}
if ($lease -isnot [System.Threading.Mutex]) {{ throw 'lease was not a Mutex' }}
[System.IO.File]::WriteAllText({ps_quote(receipt)}, 'ACQUIRED')
[void][Console]::In.ReadLine()
Exit-SessionLease -Lease $lease
[System.IO.File]::WriteAllText({ps_quote(receipt)}, 'RELEASED')
"""
    return subprocess.Popen(
        [pwsh, "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded_command(source)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
    )


def wait_for_receipt(process, receipt, expected):
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if receipt.exists():
            content = receipt.read_text(encoding="utf-8")
            if content == expected:
                return
            if content == "BUSY":
                raise AssertionError("holder failed to acquire the requested lease")
        if process.poll() is not None:
            stdout, stderr = process.communicate()
            raise AssertionError(
                f"lease child exited early ({process.returncode}); stdout={stdout!r}; stderr={stderr!r}"
            )
        time.sleep(0.02)
    raise AssertionError(f"timed out waiting for lease receipt {expected!r}")


def release_holder(process):
    if process.poll() is None:
        try:
            stdout, stderr = process.communicate("release\n", timeout=20)
        except subprocess.TimeoutExpired:
            process.kill()
            stdout, stderr = process.communicate()
            raise AssertionError(f"lease holder failed to release; stderr={stderr!r}")
    else:
        stdout, stderr = process.communicate()
    assert process.returncode == 0, f"stdout={stdout!r}; stderr={stderr!r}"


def stop_owned_child(process):
    if process.poll() is None:
        process.kill()
    process.communicate()


def test_same_account_and_session_cannot_overlap_then_release_allows_next(pwsh, tmp_path):
    receipt = tmp_path / "owner.receipt"
    owner = start_holder(pwsh, "account-A", "session-1", receipt)
    try:
        wait_for_receipt(owner, receipt, "ACQUIRED")
        contender = run_once(pwsh, "account-A", "session-1")
        assert contender.returncode == 0, contender.stderr
        assert contender.stdout.strip() == "BUSY"

        release_holder(owner)
        assert receipt.read_text(encoding="utf-8") == "RELEASED"
        next_owner = run_once(pwsh, "account-A", "session-1")
        assert next_owner.returncode == 0, next_owner.stderr
        assert next_owner.stdout.strip() == "ACQUIRED"
    finally:
        stop_owned_child(owner)


def test_different_account_or_session_can_coexist(pwsh, tmp_path):
    receipt = tmp_path / "owner.receipt"
    owner = start_holder(pwsh, "account-A", "session-1", receipt)
    try:
        wait_for_receipt(owner, receipt, "ACQUIRED")
        for account, session_id in (
            ("account-A", "session-2"),
            ("account-B", "session-1"),
        ):
            independent = run_once(pwsh, account, session_id)
            assert independent.returncode == 0, independent.stderr
            assert independent.stdout.strip() == "ACQUIRED"
        release_holder(owner)
    finally:
        stop_owned_child(owner)


def test_owner_process_exit_abandons_lease_for_next_process(pwsh, tmp_path):
    receipt = tmp_path / "owner.receipt"
    owner = start_holder(pwsh, "account-A", "session-exit", receipt)
    try:
        wait_for_receipt(owner, receipt, "ACQUIRED")
        owner.kill()
        owner.communicate()

        next_owner = run_once(pwsh, "account-A", "session-exit")
        assert next_owner.returncode == 0, next_owner.stderr
        assert next_owner.stdout.strip() == "ACQUIRED"
    finally:
        stop_owned_child(owner)


def test_empty_account_and_session_are_rejected_before_valid_lease(pwsh):
    source = load_prefix() + r"""
function Assert-Rejected([string]$account, [string]$sessionId) {
    $rejected = $false
    try {
        $bad = Enter-SessionLease -Account $account -SessionId $sessionId
        if ($bad -is [System.Threading.Mutex]) { Exit-SessionLease -Lease $bad }
    } catch { $rejected = $true }
    if (-not $rejected) { throw 'empty account or session was accepted' }
}
Assert-Rejected '' 'valid-session'
Assert-Rejected 'valid-account' ''
$valid = Enter-SessionLease -Account 'valid-account' -SessionId 'valid-session'
if ($valid -isnot [System.Threading.Mutex]) { throw 'valid lease was not acquired' }
Exit-SessionLease -Lease $valid
[Console]::Out.WriteLine('VALIDATION-OK')
"""
    result = subprocess.run(
        [pwsh, "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded_command(source)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        check=False,
        timeout=20,
    )
    assert result.returncode == 0, result.stderr
    assert result.stdout.strip() == "VALIDATION-OK"
