"""Cancel a real piece gate during its check without contacting an AI provider."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import time

import pytest


ROOT = Path(__file__).resolve().parents[1]


def read_check_artifact(path):
    # A pinned Windows runner can nest artifact paths beyond Win32 MAX_PATH.
    if os.name == "nt" and len(str(path)) >= 260:
        path = path.absolute()
        name = str(path)
        if name.startswith("\\\\?\\"):
            return path.read_bytes()
        prefix = "\\\\?\\UNC\\" + name[2:] if name.startswith("\\\\") else "\\\\?\\" + name
        return Path(prefix).read_bytes()
    return path.read_bytes()


@pytest.mark.skipif(shutil.which("pwsh") is None, reason="PowerShell 7 required")
def test_cancelled_check_retains_both_streams_and_gate_exit(tmp_path):
    kit = tmp_path / "kit"
    bin_dir = kit / "bin"
    src_dir = kit / "src"
    bin_dir.mkdir(parents=True)
    src_dir.mkdir()
    for name in (
        "piece.ps1", "owned-command.ps1", "owned-command.py", "hidden-worker.pyw",
        "codex-usage.ps1", "check-command.ps1", "piece-prompt.ps1",
    ):
        shutil.copy2(ROOT / "bin" / name, bin_dir / name)
    shutil.copy2(ROOT / "src/settings.ps1", src_dir / "settings.ps1")
    (src_dir / "accounts.ps1").write_text(
        "function Get-AiAccount { param([switch]$NoDiscovery) "
        "[pscustomobject]@{Alias='cj';Kind='codex';ConfigDir=$env:FIXTURE_CODEX_HOME} }",
        encoding="utf-8",
    )
    (bin_dir / "codex-launch.ps1").write_text(
        "function codex-cj { Set-Content result.py 'VALUE = 1'; @'\n"
        '{"type":"thread.started","thread_id":"00000000-0000-7000-8000-000000000001"}\n'
        '{"type":"item.completed","item":{"type":"file_change"}}\n'
        '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":0,'
        '"output_tokens":20,"reasoning_output_tokens":0}}\n'
        "'@ }",
        encoding="utf-8",
    )
    work = tmp_path / "work"
    work.mkdir()
    home = tmp_path / "codex"
    home.mkdir()
    prefs = tmp_path / "AIAgents"
    prefs.mkdir()
    (prefs / "routing.json").write_text('{"qc":{"to":[]}}', encoding="utf-8")
    brief = tmp_path / "brief.md"
    brief.write_text("Write result.py.", encoding="utf-8")
    queue = tmp_path / "queue"
    env = {
        **os.environ, "LOCALAPPDATA": str(tmp_path), "FIXTURE_CODEX_HOME": str(home),
        "TEMP": str(tmp_path), "TMP": str(tmp_path), "TMPDIR": str(tmp_path),
        "AIAGENTS_WORKER_EXECUTION_FILE": "", "GIT_CEILING_DIRECTORIES": str(tmp_path),
    }
    options = {"env": env, "creationflags": getattr(subprocess, "CREATE_NO_WINDOW", 0)}
    cmd = ["pwsh", "-NonInteractive", "-NoProfile", "-File", str(ROOT / "bin/queue.ps1")]
    args = ["-Queue", str(queue), "-Gate", str(bin_dir / "piece.ps1")]
    check = (
        "[Console]::WriteLine('check-stdout'); [Console]::Error.WriteLine('check-stderr'); "
        "Set-Content ready yes; Start-Sleep -Seconds 90"
    )
    subprocess.run(
        cmd + ["add", *args, "-Id", "a", "-ItemId", "W10", "-To", "cj", "-Model", "fixture",
               "-Effort", "medium", "-Dir", str(work), "-Files", "result.py",
               "-BriefFile", str(brief), "-Check", check],
        check=True, timeout=60, **options,
    )
    slot_args = [*args, "-Slot", "test"]
    stop = cmd + ["stop", *slot_args, "-Cancel"]
    slot = subprocess.Popen(cmd + ["work", *slot_args], **options)
    try:
        deadline = time.monotonic() + 75
        while not (work / "ready").exists():
            assert slot.poll() is None and time.monotonic() < deadline
            time.sleep(0.15)
        subprocess.run(stop, check=True, timeout=45, **options)
        assert slot.wait(timeout=60) == 0
        held = json.loads((queue / "held/a.json").read_text(encoding="utf-8-sig"))
        entry = held["history"][-1]
        assert entry["failure"] == "cancelled"
        assert isinstance(entry["gateExitCode"], int) and entry["gateExitCode"] != 0
        assert Path(entry["log"]).is_file()
        artifacts = [Path(path) for path in entry["checkArtifacts"]]
        assert {path.parent for path in artifacts} == {Path(entry["checkLogDirectory"])}
        stdout, = [path for path in artifacts if path.suffix == ".log"]
        stderr, = [path for path in artifacts if path.name.endswith(".stderr.partial")]
        assert b"check-stdout" in read_check_artifact(stdout)
        assert b"check-stderr" in read_check_artifact(stderr)
        assert not (queue / "done/a.json").exists()
    finally:
        if slot.poll() is None:
            subprocess.run(stop, timeout=45, **options)
            slot.wait(timeout=60)
