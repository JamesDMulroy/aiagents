import json
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "bin" / "item-close.py"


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


def _run(queue, plan, board, *extra):
    return subprocess.run(
        [
            sys.executable,
            str(SCRIPT),
            "--queue",
            str(queue),
            "--plan",
            str(plan),
            "--board",
            str(board),
            *extra,
        ],
        capture_output=True,
        text=True,
        check=False,
    )


def _setup(tmp_path, plan_data, item_ids=("X1",)):
    queue = tmp_path / "queue"
    (queue / "done").mkdir(parents=True)
    (queue / "accepted").mkdir()
    (queue / "closing").mkdir()
    (queue / "closed").mkdir()
    plan = tmp_path / "plan.json"
    plan.write_text(json.dumps(plan_data), encoding="ascii")
    board = tmp_path / "list.md"
    board.write_bytes(_board(*item_ids))
    return queue, plan, board


def _ticket(queue, name, pieces, sha="abc", stage="verified", folder="closing"):
    (queue / folder / name).write_text(
        json.dumps({"pieces": pieces, "sha": sha, "stage": stage}),
        encoding="ascii",
    )


def test_all_pieces_verified_ticks_only_item(tmp_path):
    queue, plan, board = _setup(tmp_path, {"X1": ["p1", "p2"], "X2": ["p3"]}, ("X1", "X2"))
    for piece in ("p1", "p2"):
        (queue / "done" / (piece + ".json")).write_text("{}", encoding="ascii")
        (queue / "accepted" / (piece + ".json")).write_text("{}", encoding="ascii")
    _ticket(queue, "one.json", ["p1", "p2"])
    before_other = board.read_bytes()
    result = _run(queue, plan, board)
    assert result.returncode == 0
    assert "Item X1: closed" in result.stdout
    assert "Item X2: open (0 of 1 pieces verified)" in result.stdout
    text = board.read_text(encoding="ascii")
    assert text.count("[x]") == 4
    assert text.split("### X2\n", 1)[1].count("[x]") == 0
    assert before_other != board.read_bytes()


def test_done_only_is_open_and_board_unchanged(tmp_path):
    queue, plan, board = _setup(tmp_path, {"X1": ["p1", "p2"]})
    (queue / "done" / "p1.json").write_text("{}", encoding="ascii")
    before = board.read_bytes()
    result = _run(queue, plan, board)
    assert result.returncode == 0
    assert "Item X1: open (0 of 2 pieces verified)" in result.stdout
    assert board.read_bytes() == before


def test_pushed_stage_is_not_verified(tmp_path):
    queue, plan, board = _setup(tmp_path, {"X1": ["p1"]})
    _ticket(queue, "one.json", ["p1"], stage="pushed")
    result = _run(queue, plan, board)
    assert result.returncode == 0
    assert "open (0 of 1 pieces verified)" in result.stdout


def test_dry_run_does_not_change_board(tmp_path):
    queue, plan, board = _setup(tmp_path, {"X1": ["p1"]})
    (queue / "accepted" / "p1.json").write_text("{}", encoding="ascii")
    _ticket(queue, "one.json", ["p1"])
    before = board.read_bytes()
    result = _run(queue, plan, board, "--dry-run")
    assert result.returncode == 0
    assert "Item X1: would close" in result.stdout
    assert board.read_bytes() == before


def test_one_closes_and_one_stays_open(tmp_path):
    queue, plan, board = _setup(tmp_path, {"X1": ["p1"], "X2": ["p2"]}, ("X1", "X2"))
    (queue / "accepted" / "p1.json").write_text("{}", encoding="ascii")
    _ticket(queue, "one.json", ["p1"])
    result = _run(queue, plan, board)
    assert result.returncode == 0
    assert "Item X1: closed" in result.stdout
    assert "Item X2: open (0 of 1 pieces verified)" in result.stdout


def test_invalid_inputs_exit_two_without_stdout(tmp_path):
    queue, plan, board = _setup(tmp_path, {"X1": ["p1"]})
    board_before = board.read_bytes()
    for invalid_plan in ({"X1": []}, {"X1": ["p1", "p1"]}):
        plan.write_text(json.dumps(invalid_plan), encoding="ascii")
        result = _run(queue, plan, board)
        assert result.returncode == 2
        assert result.stdout == ""
        assert board.read_bytes() == board_before
    result = _run(queue / "missing", plan, board)
    assert result.returncode == 2
    assert result.stdout == ""


def test_broken_ticket_is_skipped_and_second_run_is_ok(tmp_path):
    queue, plan, board = _setup(tmp_path, {"X1": ["p1"]})
    (queue / "accepted" / "p1.json").write_text("{}", encoding="ascii")
    (queue / "closing" / "broken.json").write_text("not json", encoding="ascii")
    _ticket(queue, "one.json", ["p1"])
    first = _run(queue, plan, board)
    second = _run(queue, plan, board)
    assert first.returncode == second.returncode == 0
    assert "closed" in first.stdout
    assert "closed" in second.stdout
