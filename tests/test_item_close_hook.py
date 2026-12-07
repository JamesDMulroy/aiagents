import json
import shutil
import subprocess
import sys
from pathlib import Path

import pytest


pytestmark = pytest.mark.skipif(shutil.which("pwsh") is None, reason="pwsh is required")
ROOT = Path(__file__).resolve().parents[1]
HOOK = ROOT / "bin" / "item-close-hook.ps1"


def _board(*item_ids):
    parts = []
    for item_id in item_ids:
        parts.extend(
            [
                "### " + item_id,
                "- [ ] Production built it",
                "- [ ] QC verified it",
                "- [ ] Pusher pushed it",
                "- [ ] Verifier verified Git and applicable live site",
            ]
        )
    return ("\n".join(parts) + "\n").encode("ascii")


def _run(queue, settings, python=sys.executable):
    return subprocess.run(
        [
            "pwsh",
            "-NoProfile",
            "-File",
            str(HOOK),
            "-QueueDir",
            str(queue),
            "-Settings",
            str(settings),
            "-Python",
            python,
        ],
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )


def _setup(tmp_path, plan_data, item_ids=("X1",), settings_name="settings.json"):
    queue = tmp_path / "queue"
    for name in ("done", "accepted", "closing", "closed"):
        (queue / name).mkdir(parents=True, exist_ok=True)
    plan = queue / "item-plan.json"
    plan.write_text(json.dumps(plan_data), encoding="ascii")
    board = tmp_path / "list.md"
    board.write_bytes(_board(*item_ids))
    settings = tmp_path / settings_name
    settings.write_text(json.dumps({"board": str(board)}), encoding="ascii")
    return queue, plan, board, settings


def _ticket(queue, name, pieces, stage="verified"):
    (queue / "closing" / name).write_text(
        json.dumps({"pieces": pieces, "sha": "abc", "stage": stage}),
        encoding="ascii",
    )


def _verify_piece(queue, piece):
    (queue / "done" / (piece + ".json")).write_text("{}", encoding="ascii")
    (queue / "accepted" / (piece + ".json")).write_text("{}", encoding="ascii")


def test_settings_without_board_is_not_configured(tmp_path):
    queue, _, _, settings = _setup(tmp_path, {"X1": ["p1"]})
    settings.write_text("{}", encoding="ascii")
    result = _run(queue, settings)
    assert result.returncode == 0
    assert result.stdout.strip() == "item-close: not configured"
    assert not (queue / "closing" / "events.log").exists()


def test_missing_settings_is_not_configured(tmp_path):
    queue, _, _, _ = _setup(tmp_path, {"X1": ["p1"]})
    result = _run(queue, tmp_path / "missing.json")
    assert result.returncode == 0
    assert result.stdout.strip() == "item-close: not configured"


def test_missing_queue_is_reported(tmp_path):
    settings = tmp_path / "settings.json"
    settings.write_text("{}", encoding="ascii")
    result = _run(tmp_path / "missing-queue", settings)
    assert result.returncode == 0
    assert result.stdout.strip() == "item-close: no queue folder"


def test_configured_verified_item_is_closed_and_logged(tmp_path):
    queue, _, board, settings = _setup(tmp_path, {"X1": ["p1", "p2"]})
    _verify_piece(queue, "p1")
    _verify_piece(queue, "p2")
    _ticket(queue, "one.json", ["p1", "p2"])
    result = _run(queue, settings)
    assert result.returncode == 0
    assert "Item X1: closed" in result.stdout
    assert board.read_text(encoding="ascii").count("[x]") == 4
    log = (queue / "closing" / "events.log").read_text(encoding="ascii")
    assert "item-close: Item X1: closed" in log


def test_open_item_is_logged_without_changing_board(tmp_path):
    queue, _, board, settings = _setup(tmp_path, {"X1": ["p1", "p2"]})
    _verify_piece(queue, "p1")
    _ticket(queue, "one.json", ["p1", "p2"])
    before = board.read_bytes()
    result = _run(queue, settings)
    assert result.returncode == 0
    assert board.read_bytes() == before
    assert "open (" in (queue / "closing" / "events.log").read_text(encoding="ascii")


def test_item_plan_setting_is_honored(tmp_path):
    queue, _, board, settings = _setup(tmp_path, {"X1": ["p1"]})
    alternate = tmp_path / "alternate-plan.json"
    alternate.write_text(json.dumps({"X1": ["p1"]}), encoding="ascii")
    settings.write_text(json.dumps({"board": str(board), "itemPlan": str(alternate)}), encoding="ascii")
    _verify_piece(queue, "p1")
    _ticket(queue, "one.json", ["p1"])
    result = _run(queue, settings)
    assert result.returncode == 0
    assert "Item X1: closed" in result.stdout


def test_invalid_plan_is_reported_and_board_is_unchanged(tmp_path):
    queue, plan, board, settings = _setup(tmp_path, {"X1": ["p1"]})
    plan.write_text("not json", encoding="ascii")
    before = board.read_bytes()
    result = _run(queue, settings)
    assert result.returncode == 0
    assert "item-close: failed (exit 2)" in result.stdout
    assert board.read_bytes() == before


def test_close_tick_contains_one_hook_call():
    text = (ROOT / "bin" / "close-tick.ps1").read_text(encoding="ascii")
    assert text.count("item-close-hook.ps1") == 1
