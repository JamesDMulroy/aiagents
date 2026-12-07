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
    )
    return result


def test_complete_piece_keeps_code_pass_in_done_regardless_of_autoaccept(tmp_path):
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
        "function Write-QueueEvent { param($Data) }\n"
        "Invoke-Expression $fn.Extent.Text\n"
        "foreach ($auto in @($false, $true)) {\n"
        "  $script:movedTo = $null\n"
        "  $p = @{ id = 'code-piece'; autoAccept = $auto; attempts = 0; step = 0; maxAttempts = 3; history = @(); escalate = @() }\n"
        "  $state = Complete-Piece $p 0 'pass.log' 'slot'\n"
        "  if ($state -ne 'done' -or $script:movedTo -ne 'done') { throw \"autoAccept=$auto routed to $state\" }\n"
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
