import argparse
import json
import math
import os
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any


def parse_time(value: Any) -> datetime | None:
    try:
        parsed = datetime.fromisoformat(value)
    except (TypeError, ValueError):
        return None
    if parsed.tzinfo is None:
        return None
    try:
        return parsed.astimezone(timezone.utc)
    except OverflowError:
        return None


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("ledger", nargs="?")
    parser.add_argument("--ledger", dest="ledger_option")
    parser.add_argument("--expect", required=True)
    parser.add_argument("--hours", type=float, default=4)
    parser.add_argument("--json", action="store_true", dest="as_json")
    parser.add_argument("--now")
    return parser.parse_args()


def read_counts(path: Path, expected: list[str], start: datetime, now: datetime) -> dict[str, int]:
    counts = {worker: 0 for worker in expected}
    if not path.is_file():
        return counts
    try:
        stream = path.open(encoding="utf-8")
    except OSError:
        return counts
    with stream:
        for line in stream:
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not isinstance(record, dict):
                continue
            at = parse_time(record.get("at"))
            worker = record.get("to")
            if isinstance(worker, str) and at is not None and worker in counts and start <= at <= now:
                counts[worker] += 1
    return counts


def main() -> int:
    args = parse_arguments()
    if args.hours < 0 or not math.isfinite(args.hours):
        raise SystemExit("--hours must be a finite, non-negative number")
    now = parse_time(args.now) if args.now else datetime.now(timezone.utc)
    if now is None:
        raise SystemExit("--now must be an ISO time with an offset")

    expected = [worker.strip() for worker in args.expect.split(",") if worker.strip()]
    ledger_name = args.ledger_option or args.ledger or os.environ.get("AIAGENTS_LEDGER")
    if not ledger_name:
        print("ledger path is required: provide a ledger argument or set AIAGENTS_LEDGER", file=sys.stderr)
        return 2

    start = now - timedelta(hours=args.hours)
    counts = read_counts(Path(ledger_name), expected, start, now)
    unused = [worker for worker in expected if counts[worker] == 0]
    hours: int | float = int(args.hours) if args.hours.is_integer() else args.hours
    if args.as_json:
        print(json.dumps({"hours": hours, "counts": counts, "unused": unused}, separators=(",", ":")))
    else:
        for worker in expected:
            print(f"{worker} {counts[worker]}")
        print(f"unused: {','.join(unused) if unused else 'none'}")
    return 1 if unused else 0


if __name__ == "__main__":
    raise SystemExit(main())
