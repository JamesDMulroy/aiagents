"""Helpers for deciding when a model should be stepped up."""

import argparse
import json
import os
import sys

FAILURES = {"fail", "stopped", "error", "check-timeout"}
SUCCESS = {"pass", "done"}


def consecutive_failures(rows: list[dict], model: str) -> int:
    """Return the trailing count of failures for ``model``."""
    count = 0
    for row in rows:
        if row.get("model") != model:
            continue
        result = row.get("result", row.get("status"))
        if isinstance(result, str) and (
            result in SUCCESS or result.startswith("ok-over-cap")
        ):
            count = 0
        elif result in FAILURES:
            count += 1
    return count


def needs_step_up(rows: list[dict], model: str, limit: int = 2) -> bool:
    """Return whether ``model`` has reached the failure step-up limit."""
    return consecutive_failures(rows, model) >= limit


def main(argv: list[str] | None = None) -> int:
    """Print per-model piece statistics."""
    parser = argparse.ArgumentParser()
    parser.add_argument("--file")
    options = parser.parse_args(argv)
    if options.file is None:
        appdata = os.environ.get("LOCALAPPDATA")
        if not appdata:
            parser.error("--file is required when LOCALAPPDATA is unset")
        options.file = os.path.join(appdata, "AIAgents", "pieces.jsonl")
    try:
        with open(options.file, encoding="utf-8") as handle:
            rows = []
            for line in handle:
                try:
                    rows.append(json.loads(line))
                except json.JSONDecodeError:
                    continue
    except FileNotFoundError:
        return 2
    grouped: dict[str, list[dict]] = {}
    for row in rows:
        if isinstance(row, dict) and isinstance(row.get("model"), str):
            grouped.setdefault(row["model"], []).append(row)
    for model in sorted(grouped):
        model_rows = grouped[model]
        failure_count = consecutive_failures(model_rows, model)
        state = "STEP-UP" if needs_step_up(model_rows, model) else "ok"
        print(f"{model} {failure_count} {state}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
