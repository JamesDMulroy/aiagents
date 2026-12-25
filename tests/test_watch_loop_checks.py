from pathlib import Path
import shutil
import subprocess

import pytest


pytestmark = pytest.mark.skipif(shutil.which("pwsh") is None, reason="pwsh is required")
ROOT = Path(__file__).resolve().parents[1]


def write_script(path, body):
    path.write_text(body, encoding="ascii", newline="\n")
    return path


def run_watch(tmp_path, extra=(), max_cycles=1):
    watch = write_script(tmp_path / "watch.ps1", "Write-Output '{\"queue\":\"none\"}'\n")
    log = tmp_path / "watch.log"
    event = tmp_path / "events.log"
    command = [
        "pwsh",
        "-NoProfile",
        "-File",
        str(ROOT / "bin" / "watch-loop.ps1"),
        "-WatchScript",
        str(watch),
        "-Queue",
        "box-a",
        "-LogFile",
        str(log),
        "-EventFile",
        str(event),
        "-PauseSeconds",
        "0",
        "-MaxCycles",
        str(max_cycles),
        *map(str, extra),
    ]
    result = subprocess.run(command, capture_output=True, text=True, timeout=120)
    assert result.returncode == 0
    return event.read_text(encoding="ascii").splitlines()


def test_both_checks_append_results(tmp_path):
    harness = write_script(tmp_path / "harness.ps1", "Write-Output 'unused: jimmy'\nexit 1\n")
    slot = write_script(tmp_path / "slot.ps1", "Write-Output 'empty: box-b-2'\n")

    lines = run_watch(
        tmp_path,
        ["-HarnessCheckScript", harness, "-SlotReportScript", slot],
    )

    assert sum("harness-use exit=1 : unused: jimmy" in line for line in lines) == 1
    assert sum("slot-fill exit=0 : empty: box-b-2" in line for line in lines) == 1


def test_neither_check_keeps_existing_event_shape(tmp_path):
    lines = run_watch(tmp_path)

    assert not any("harness-use" in line or "slot-fill" in line for line in lines)


def test_missing_harness_does_not_stop_slot_check(tmp_path):
    slot = write_script(tmp_path / "slot.ps1", "Write-Output 'empty: box-b-2'\n")

    lines = run_watch(
        tmp_path,
        [
            "-HarnessCheckScript",
            tmp_path / "missing.ps1",
            "-SlotReportScript",
            slot,
        ],
    )

    assert any("harness-use failed" in line or "harness-use exit=" in line for line in lines)
    assert any("slot-fill exit=0 : empty: box-b-2" in line for line in lines)


def test_check_arguments_are_forwarded(tmp_path):
    received = tmp_path / "received.txt"
    slot = write_script(
        tmp_path / "slot.ps1",
        "[IO.File]::WriteAllText('%s', ($args -join '|'))\nWrite-Output 'empty: box-b-2'\n"
        % str(received).replace("'", "''"),
    )
    config = tmp_path / "slot-config.json"
    slots = tmp_path / "slots.json"

    run_watch(
        tmp_path,
        [
            "-SlotReportScript",
            slot,
            "-SlotReportConfig",
            config,
            "-SlotsFile",
            slots,
        ],
    )

    arguments = received.read_text(encoding="ascii")
    assert "-ConfigPath|%s" % config in arguments
    assert "-SlotsFile|%s" % slots in arguments


def test_max_cycles_runs_checks_each_cycle(tmp_path):
    harness = write_script(tmp_path / "harness.ps1", "Write-Output 'unused: jimmy'\n")

    lines = run_watch(tmp_path, ["-HarnessCheckScript", harness], max_cycles=2)

    assert sum("harness-use exit=0 : unused: jimmy" in line for line in lines) == 2
