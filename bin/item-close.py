#!/usr/bin/env python3
"""Close board items whose planned pieces have all been verified."""

import argparse
import importlib.util
import json
import sys
from pathlib import Path
from typing import Any


_STAGE_KEYS = ("worked", "qc", "pushed", "verified")


def _load(name: str) -> Any:
    path = Path(__file__).with_name(name)
    spec = importlib.util.spec_from_file_location(path.stem.replace("-", "_"), path)
    if spec is None or spec.loader is None:
        raise ImportError("cannot load %s" % (path,))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _read_plan(path: Path) -> dict[str, list[str]]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, ValueError) as exc:
        raise ValueError("plan is not valid JSON") from exc
    if not isinstance(data, dict):
        raise ValueError("plan must be an object")
    result: dict[str, list[str]] = {}
    for item_id, pieces in data.items():
        if not isinstance(item_id, str) or not item_id:
            raise ValueError("item ids must be non-empty strings")
        if not isinstance(pieces, list) or not pieces:
            raise ValueError("each item list must be non-empty")
        if any(not isinstance(piece, str) or not piece for piece in pieces):
            raise ValueError("piece ids must be non-empty strings")
        if len(set(pieces)) != len(pieces):
            raise ValueError("piece ids must be distinct")
        result[item_id] = pieces
    return result


def _tickets(queue: Path) -> list[dict[str, object]]:
    tickets: list[dict[str, object]] = []
    for folder in (queue / "closing", queue / "closed"):
        if not folder.is_dir():
            continue
        for path in folder.glob("*.json"):
            try:
                ticket = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, UnicodeError, ValueError):
                continue
            if not isinstance(ticket, dict):
                continue
            pieces = ticket.get("pieces")
            sha = ticket.get("sha")
            stage = ticket.get("stage")
            if (
                not isinstance(pieces, list)
                or not isinstance(sha, str)
                or not isinstance(stage, str)
                or any(not isinstance(piece, str) for piece in pieces)
            ):
                continue
            tickets.append(ticket)
    return tickets


def _evidence(queue: Path, piece_ids: list[str], tickets: list[dict[str, object]]) -> dict[str, dict[str, bool]]:
    pushed = {
        piece
        for ticket in tickets
        if ticket["sha"]
        for piece in ticket["pieces"]
    }
    verified = {
        piece
        for ticket in tickets
        if ticket["sha"] and ticket["stage"] == "verified"
        for piece in ticket["pieces"]
    }
    evidence: dict[str, dict[str, bool]] = {}
    for piece in piece_ids:
        accepted = (queue / "accepted" / (piece + ".json")).exists()
        worked = accepted or (queue / "done" / (piece + ".json")).exists()
        evidence[piece] = {
            "worked": worked,
            "qc": accepted,
            "pushed": piece in pushed,
            "verified": piece in verified,
        }
    return evidence


def close_items(queue: Path, plan: dict[str, list[str]], board: Path, dry_run: bool) -> list[str]:
    stages_module = _load("item-stages.py")
    board_module = _load("item-board.py")
    tickets = _tickets(queue)
    output: list[str] = []
    for item_id, piece_ids in plan.items():
        evidence = _evidence(queue, piece_ids, tickets)
        summary = stages_module.derive_stages(piece_ids, evidence)
        verified_count = sum(1 for piece_id in piece_ids if evidence[piece_id]["verified"])
        complete = all(summary[key] for key in _STAGE_KEYS)
        if complete and dry_run:
            output.append("Item %s: would close" % item_id)
        elif complete:
            board_module.update_item_board(
                board,
                item_id,
                {key: True for key in _STAGE_KEYS},
            )
            output.append("Item %s: closed" % item_id)
        else:
            output.append(
                "Item %s: open (%d of %d pieces verified)"
                % (item_id, verified_count, len(piece_ids))
            )
    return output


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="item-close")
    parser.add_argument("--queue", required=True)
    parser.add_argument("--plan", required=True)
    parser.add_argument("--board", required=True)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv)
    queue = Path(args.queue)
    plan_path = Path(args.plan)
    board = Path(args.board)
    try:
        if not queue.is_dir():
            raise ValueError("queue folder is missing")
        if not plan_path.is_file():
            raise ValueError("plan is missing")
        if not board.is_file():
            raise ValueError("board is missing")
        plan = _read_plan(plan_path)
    except ValueError as exc:
        print("item-close: %s" % exc, file=sys.stderr)
        return 2
    try:
        for line in close_items(queue, plan, board, args.dry_run):
            print(line)
    except (OSError, ValueError, ImportError) as exc:
        print("item-close: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
