import json
import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest


PWSH = shutil.which("pwsh")
QUEUE_DEPENDENCIES = (
    "check-command.ps1",
    "placement.ps1",
    "session-lease.ps1",
    "repository-lease.ps1",
)


def make_pack_fixture(tmp_path):
    repo = Path(__file__).resolve().parents[1]
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    for name in ("queue.ps1", *QUEUE_DEPENDENCIES):
        shutil.copy2(repo / "bin" / name, bin_dir / name)

    queue = tmp_path / "queue"
    (queue / "done").mkdir(parents=True)
    work = tmp_path / "work"
    work.mkdir()
    (work / "brief.md").write_text("a" * 2000, encoding="utf-8")
    (work / "result.txt").write_text("ok\n", encoding="utf-8")
    piece = {
        "id": "p1",
        "itemId": "0.7",
        "seq": 1,
        "attempts": 1,
        "maxAttempts": 3,
        "dir": str(work),
        "files": ["result.txt"],
        "check": "exit 0",
        "briefFile": "brief.md",
        "notes": ["n" * 500],
        "history": [{"to": "x", "model": "m"}],
    }
    (queue / "done" / "p1.json").write_text(json.dumps(piece), encoding="utf-8")
    return bin_dir / "queue.ps1", queue


def run_pack(script, queue, *extra):
    return subprocess.run(
        [
            PWSH,
            "-NoProfile",
            "-NonInteractive",
            "-File",
            str(script),
            "pack",
            "-Queue",
            str(queue),
            "-PackState",
            "done",
            "-Id",
            "p1",
            *extra,
        ],
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=120,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
    )


@pytest.mark.skipif(PWSH is None, reason="PowerShell 7 (pwsh) is required")
def test_pack_cuts_brief_and_emits_piece_header(tmp_path):
    script, queue = make_pack_fixture(tmp_path)
    result = run_pack(script, queue)

    assert result.returncode == 0, result.stderr
    assert any(line.startswith("== p1") for line in result.stdout.splitlines())
    assert "[cut]" in result.stdout
    assert not any(len(run) > 600 for run in re.findall(r"a+", result.stdout))


@pytest.mark.skipif(PWSH is None, reason="PowerShell 7 (pwsh) is required")
def test_pack_cuts_last_reviewer_note_to_300_letters(tmp_path):
    script, queue = make_pack_fixture(tmp_path)
    result = run_pack(script, queue)

    assert result.returncode == 0, result.stderr
    note_line = next(line for line in result.stdout.splitlines() if line.startswith("last reviewer note: "))
    note = note_line.removeprefix("last reviewer note: ")
    assert note == "n" * 300 + " [cut]"


@pytest.mark.skipif(PWSH is None, reason="PowerShell 7 (pwsh) is required")
def test_pack_full_refuses_piece_without_check_log(tmp_path):
    script, queue = make_pack_fixture(tmp_path)
    result = run_pack(script, queue, "-Full")

    output = result.stdout + result.stderr
    assert result.returncode != 0
    assert "missing required check log evidence" in output
    assert "a" * 2000 not in output
