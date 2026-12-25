"""Summarise cached input tokens in the AIAgents piece log."""

import argparse
import json
import os
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Literal


def read_lines(path: Path) -> list[Any]:
    """Read JSONL records, preserving malformed lines for skipped counts."""
    with path.open(encoding="utf-8") as handle:
        lines = []
        for line in handle:
            try:
                lines.append(json.loads(line))
            except json.JSONDecodeError:
                lines.append(line)
        return lines


def _time(value: str) -> datetime:
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    return parsed.replace(tzinfo=timezone.utc) if parsed.tzinfo is None else parsed


def _share(cached: int, input_tokens: int) -> float | Literal["-"]:
    return round(100 * cached / input_tokens, 1) if input_tokens else "-"


def _percent(value: float | Literal["-"]) -> str:
    return f"{value}%" if value != "-" else "-"


def _row(worker: str, model: str, bucket: dict[str, int]) -> dict[str, Any]:
    """Build a public summary row from token counters."""
    return {
        "to": worker, "model": model,
        **{key: bucket[key] for key in ("pieces", "input", "cached")},
        **{f"{prefix}share": _share(bucket[f"{prefix}cached"], bucket[f"{prefix}input"])
           for prefix in ("", "first_", "resumed_")},
    }


def summarise(records: list[Any], since: str | None, now: str | None) -> dict[str, Any]:
    """Aggregate worker/model input and cache shares from JSONL records."""
    current = _time(now) if now else datetime.now(timezone.utc)
    delta = None
    if since:
        amount = int(since[:-1])
        delta = timedelta(hours=amount) if since.endswith("h") else (
            timedelta(days=amount) if since.endswith("d") else None
        )
        if delta is None:
            raise ValueError("--since must use hours (h) or days (d)")
    cutoff = current - delta if delta else None
    seen: set[tuple[str, str, str]] = set()
    groups: dict[tuple[str, str], dict[str, int]] = {}
    counters = ("pieces", "input", "cached", "first_input", "first_cached",
                "resumed_input", "resumed_cached")
    skipped = 0
    for record in records:
        if not isinstance(record, dict) or "in" not in record:
            skipped += 1
            continue
        try:
            input_tokens = int(record["in"])
            cached = int(record.get("cached", 0) or 0)
        except (TypeError, ValueError):
            skipped += 1
            continue
        if input_tokens <= 0:
            skipped += 1
            continue
        key = (str(record.get("to", "")), str(record.get("model", "")))
        session = str(record.get("session") or "")
        identity = (*key, session)
        resumed = bool(session and identity in seen)
        if session:
            seen.add(identity)
        if cutoff:
            try:
                if not record.get("at") or _time(str(record["at"])) < cutoff:
                    continue
            except (TypeError, ValueError):
                continue
        bucket = groups.setdefault(key, dict.fromkeys(counters, 0))
        bucket["pieces"] += 1
        bucket["input"] += input_tokens
        bucket["cached"] += cached
        category = "resumed" if resumed else "first"
        bucket[f"{category}_input"] += input_tokens
        bucket[f"{category}_cached"] += cached
    rows = [_row(worker, model, bucket) for (worker, model), bucket in groups.items()]
    rows.sort(key=lambda row: (-row["input"], row["to"], row["model"]))
    total = _row("total", "", {
        key: sum(group[key] for group in groups.values()) for key in counters
    })
    return {"rows": rows, "total": total, "skipped": skipped}


def format_table(summary: dict[str, Any]) -> str:
    """Format the summary as a plain text table and footer."""
    rows = summary["rows"] + [summary["total"]]
    lines = ["worker  model  pieces  input  cached  share  first  resumed"]
    for row in rows:
        lines.append("  ".join(str(value) for value in (
            row["to"], row["model"], row["pieces"], row["input"],
            row["cached"], _percent(row["share"]),
            _percent(row["first_share"]), _percent(row["resumed_share"]),
        )))
    for row in summary.get("low", []):
        lines.append(f'LOW {row["to"]} {row["model"]}: {row["share"]}%')
    lines.append(f'skipped={summary["skipped"]}')
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    """Parse options, read the log, and print its cache-share summary."""
    parser = argparse.ArgumentParser(description=__doc__)
    default = (Path(os.environ["LOCALAPPDATA"]) / "AIAgents" / "pieces.jsonl"
               if os.environ.get("LOCALAPPDATA") else
               Path.home() / ".local" / "state" / "AIAgents" / "pieces.jsonl")
    parser.add_argument("--log", type=Path, default=default)
    parser.add_argument("--since")
    parser.add_argument("--now")
    parser.add_argument("--low", type=float)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    try:
        summary = summarise(read_lines(args.log), args.since, args.now)
    except FileNotFoundError:
        print(f"Log file not found: {args.log}", file=sys.stderr)
        return 2
    if args.low is not None:
        summary["low"] = [row for row in summary["rows"]
                          if row["pieces"] >= 5 and row["share"] != "-"
                          and row["share"] < args.low]
    print(json.dumps(summary) if args.json else format_table(summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
