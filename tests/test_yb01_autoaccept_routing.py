"""Behavior coverage for AutoAccept and QC acceptance.

The former source-regex test required unconditional AutoAccept to bypass QC.
That expectation is obsolete and conflicts with the owner's explicit QC-before-accept rule.
These tests execute the real PowerShell functions and CLI paths instead.
"""

import json
import os
from pathlib import Path
import shutil
import subprocess


ROOT = Path(__file__).resolve().parents[1]
QUEUE_SCRIPT = ROOT / "bin" / "queue.ps1"


def _pwsh(script_path, *, env):
    pwsh = shutil.which("pwsh")
    assert pwsh, "PowerShell 7 (pwsh) is required for queue behavior tests"
    result = subprocess.run(
        [pwsh, "-NoProfile", "-NonInteractive", "-File", str(script_path)],
        capture_output=True,
        text=True,
        env=env,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        check=False,
        timeout=45,
    )
    return result


def test_complete_piece_limits_autoaccept_to_plans_with_a_followup(tmp_path):
    source = QUEUE_SCRIPT.read_text(encoding="utf-8")
    harness = tmp_path / "complete-piece.ps1"
    harness.write_text(
        "$ErrorActionPreference = 'Stop'\n"
        "$ast = [System.Management.Automation.Language.Parser]::ParseInput("
        f"[IO.File]::ReadAllText('{str(QUEUE_SCRIPT).replace(chr(39), chr(39) * 2)}'),"
        "[ref]$null, [ref]$null)\n"
        "$fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Complete-Piece' }, $true)\n"
        "if (-not $fn) { throw 'Complete-Piece not found in AST' }\n"
        "function Get-Step { param($P) @{ to = 'stub'; model = 'stub' } }\n"
        "function Save-Piece { param($State, $Piece) }\n"
        "function Move-Piece { param($PieceId, $FromState, $ToState) $script:movedTo = $ToState; $true }\n"
        "function Save-PieceCommit { param($Piece) }\n"
        "function Write-QueueEvent { param($Data) $script:event = $Data }\n"
        "Invoke-Expression $fn.Extent.Text\n"
        "$cases = @(\n"
        "  @{id='code-piece'; auto=$true; onPass='exit 0'; want='done'}\n"
        "  @{id='EXPLAIN-PLAN'; auto=$true; onPass='exit 0'; want='done'}\n"
        "  @{id='PLAN-ready'; auto=$false; onPass='exit 0'; want='done'}\n"
        "  @{id='PLAN-ready'; auto=$true; onPass=''; want='done'}\n"
        "  @{id='PLAN-ready'; auto=$true; onPass='exit 0'; want='accepted'}\n"
        ")\n"
        "foreach ($case in $cases) {\n"
        "  $script:movedTo = $null; $script:event = $null\n"
        "  $p = @{ id = $case.id; autoAccept = $case.auto; onPass = $case.onPass; attempts = 0; step = 0; maxAttempts = 3; history = @(); escalate = @() }\n"
        "  $state = Complete-Piece $p 0 'pass.log' 'slot'\n"
        "  if ($state -ne $case.want -or $script:movedTo -ne $case.want) { throw \"$($case.id) routed to $state\" }\n"
        "  $auto = $case.want -eq 'accepted'\n"
        "  $eventName = if ($auto) { 'accepted' } else { 'passed' }\n"
        "  if ($null -eq $script:event -or $script:event.auto -ne $auto -or $script:event.event -ne $eventName) { throw 'incorrect auto-accept event' }\n"
        "}\n",
        encoding="utf-8",
    )
    # Keep a useful assertion here so the test also proves it parsed the intended source.
    assert "Complete-Piece" in source
    env = os.environ.copy()
    result = _pwsh(harness, env=env)
    assert result.returncode == 0, result.stdout + result.stderr


def test_accept_cli_requires_qc_accept_verdict_when_qc_is_routed(tmp_path):
    local_app_data = tmp_path / "localappdata"
    config_dir = local_app_data / "AIAgents"
    config_dir.mkdir(parents=True)
    (config_dir / "routing.json").write_text(
        json.dumps({"qc": {"to": "reviewer"}}), encoding="utf-8"
    )
    queue = tmp_path / "queue"
    done = queue / "done"
    done.mkdir(parents=True)
    (queue / "accepted").mkdir()
    (queue / "qc" / "piece").mkdir(parents=True)
    (queue / "events.jsonl").write_text("", encoding="utf-8")
    (done / "piece.json").write_text(json.dumps({"id": "piece"}), encoding="utf-8")

    env = os.environ.copy()
    env["LOCALAPPDATA"] = str(local_app_data)
    env.pop("QUEUE_LEAD_ACCEPT", None)
    cli = tmp_path / "accept.ps1"
    cli.write_text(
        f"& '{str(QUEUE_SCRIPT).replace(chr(39), chr(39) * 2)}' accept -Queue "
        f"'{str(queue).replace(chr(39), chr(39) * 2)}' -Id piece\n"
        "exit $LASTEXITCODE\n",
        encoding="utf-8",
    )

    rejected = _pwsh(cli, env=env)
    assert rejected.returncode != 0, "accept must reject a done piece without ACCEPT verdict"
    assert "Acceptance validation failed" in (rejected.stdout + rejected.stderr)
    log_dir = queue / "logs"
    latest_log = sorted(log_dir.glob("accept-*.log"), key=lambda p: p.stat().st_mtime)[-1]
    diagnostics = latest_log.read_text(encoding="utf-8", errors="replace")
    assert "ACCEPTANCE.json" in diagnostics
    assert (done / "piece.json").exists()
    assert not (queue / "accepted" / "piece.json").exists()

    verdict = queue / "qc" / "piece" / "VERDICT.txt"
    verdict.write_text("ACCEPT\nreviewer evidence\n", encoding="utf-8")
    still_rejected = _pwsh(cli, env=env)
    assert still_rejected.returncode != 0, "verdict text alone must not accept a piece"
    assert "Acceptance validation failed" in (still_rejected.stdout + still_rejected.stderr)
    assert (done / "piece.json").exists()
    assert not (queue / "accepted" / "piece.json").exists()
    events = [json.loads(line) for line in
              (queue / "events.jsonl").read_text(encoding="utf-8").splitlines() if line]
    assert not any(event.get("event") == "accepted" for event in events)
