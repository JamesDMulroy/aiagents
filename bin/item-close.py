#!/usr/bin/env python3
"""Close board items whose planned pieces have all been verified."""

import argparse
import hashlib
import re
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


def _read_plan(path: Path) -> dict:
    data = json.loads(path.read_text(encoding="utf-8-sig"))
    if not isinstance(data, dict) or not data:
        raise ValueError("plan must be a nonempty object")
    seen = set()
    for item_id, item in data.items():
        if not item_id.strip():
            raise ValueError("empty item id")
        if isinstance(item, list):
            item = data[item_id] = {"pieces": item}  # unmarked plans stay open
        if not isinstance(item, dict) or not isinstance(item.get("pieces"), list) or not item["pieces"]:
            raise ValueError("each item needs pieces")
        for piece in item["pieces"]:
            if not isinstance(piece, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", piece) or piece in seen:
                raise ValueError("unsafe or repeated piece id")
            seen.add(piece)
    return data


def _tickets(queue):
    closed = queue / "closing" / "closed"
    for path in closed.glob("*.json"):
        try:
            t = json.loads(path.read_text(encoding="utf-8-sig"))
            sha = t["sha"]
            if t["stage"] != "verified" or not re.fullmatch(r"(?:[a-f0-9]{40}|[a-f0-9]{64})", sha):
                continue
            if not isinstance(t["pieces"], list) or not isinstance(t["itemIds"], list):
                continue
            if all((closed / f"{path.stem}.{stage}.txt").read_text(encoding="utf-8-sig").strip() == f"{label} {sha}"
                   for stage, label in (("push", "PUSHED"), ("verify", "VERIFIED"))):
                yield t
        except (OSError, ValueError, TypeError, KeyError):
            continue


def _check(queue, item, piece, tickets, digest):
    raw = (queue / "accepted" / (piece + ".json")).read_bytes()
    record = json.loads(raw)
    if record["id"] != piece or record["itemId"] != item:
        return "wrong item association"
    if not str(record.get("check") or "").strip() or record["history"][-1]["rc"] != 0:
        return "missing passing check"
    provenance = json.loads((queue / "acceptance" / (piece + ".json")).read_bytes())
    review = (queue / "qc" / piece / "ACCEPTANCE.json").read_bytes()
    receipt = json.loads(review)
    bound = hashlib.sha256(raw).hexdigest()
    if (provenance["status"] != "accepted" or provenance["id"] != piece
            or provenance["producer_record_sha256"] != bound
            or provenance["receipt_sha256"] != hashlib.sha256(review).hexdigest()
            or receipt["producer_record_sha256"] != bound or receipt["piece_id"] != piece):
        return "invalid QC binding"
    if digest(record) != provenance["acceptedHash"]:
        return "changed after acceptance; boxes unticked"
    if not any(piece in t["pieces"] and item in t["itemIds"]
               and t.get("producerHashes", {}).get(piece) == bound for t in tickets):
        return "missing matching push and verification receipts"
    return None


def close_items(queue, plan, board, dry_run):
    boards = _load("item-board.py")
    digest = _load("accept-piece.py").accepted_hash
    tickets = list(_tickets(queue))
    output = []
    for item_id, item in plan.items():
        errors = []
        if item.get("listComplete") is not True:
            errors.append("piece list not complete")
        steps = item.get("leadSteps", [])
        ids = set()
        if not isinstance(steps, list):
            errors.append("invalid leadSteps")
        else:
            for step in steps:
                if (not isinstance(step, dict) or not all(isinstance(step.get(k), str) and step[k].strip()
                                                         for k in ("id", "evidence")) or step["id"] in ids):
                    errors.append("missing lead step identity or evidence")
                else:
                    ids.add(step["id"])
        count = 0
        for piece in item["pieces"]:
            try:
                reason = _check(queue, item_id, piece, tickets, digest)
            except (ValueError, OSError, TypeError, IndexError, KeyError, AttributeError) as exc:
                reason = f"invalid or missing evidence ({exc})"
            if reason:
                errors.append(f"piece {piece} {reason}")
            else:
                count += 1
        if not dry_run:
            boards.update_item_board(board, item_id, {k: not errors for k in _STAGE_KEYS})
        status = "would close" if dry_run else "closed"
        if errors:
            status = f"open ({count} of {len(item['pieces'])} pieces verified)"
        output.append(f"Item {item_id}: {status}")
        output.extend(f"item {item_id}: {reason}" for reason in errors)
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
