import importlib.util
import json
import subprocess
import sys
from pathlib import Path


SCRIPT = Path(__file__).parents[1] / "bin" / "cache-share.py"
SPEC = importlib.util.spec_from_file_location("cache_share", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def test_source_size_and_line_width() -> None:
    lines = SCRIPT.read_text(encoding="utf-8").splitlines()
    assert len(lines) < 150
    for path in (SCRIPT, Path(__file__)):
        assert all(len(line) <= 100 for line in path.read_text(encoding="utf-8").splitlines())


def write_log(path: Path, records: list[object]) -> None:
    path.write_text(
        "\n".join(
            item if isinstance(item, str) else json.dumps(item)
            for item in records
        ) + "\n",
        encoding="utf-8",
    )


def test_summary_aggregates_rows_and_sessions(tmp_path: Path) -> None:
    records = [
        {"to": "cj", "model": "m1", "in": 1000, "cached": 800,
         "session": "s1"},
        {"to": "cj", "model": "m1", "in": 1000, "cached": 0,
         "session": "s1"},
        {"to": "cf", "model": "m2", "in": 500, "cached": 500,
         "session": "s2"},
    ]
    path = tmp_path / "pieces.jsonl"
    write_log(path, records)

    summary = MODULE.summarise(MODULE.read_lines(path), None, None)
    rows = summary["rows"]
    assert rows == [
        {"to": "cj", "model": "m1", "pieces": 2, "input": 2000,
         "cached": 800, "share": 40.0, "first_share": 80.0,
         "resumed_share": 0.0},
        {"to": "cf", "model": "m2", "pieces": 1, "input": 500,
         "cached": 500, "share": 100.0, "first_share": 100.0,
         "resumed_share": "-"},
    ]
    assert summary["total"] == {
        "to": "total", "model": "", "pieces": 3, "input": 2500,
        "cached": 1300, "share": 52.0, "first_share": 86.7,
        "resumed_share": 0.0,
    }


def test_windows_skip_malformed_and_missing_input(tmp_path: Path) -> None:
    path = tmp_path / "pieces.jsonl"
    write_log(path, [
        {"at": "2026-12-06T10:00:00Z", "to": "a", "model": "m",
         "in": 10, "cached": 5, "session": "s"},
        {"at": "2026-12-04T13:00:00Z", "to": "b", "model": "m",
         "in": 20, "cached": 10, "session": "t"},
        {"to": "c", "model": "m", "in": 30, "cached": 10},
        "not json",
        {"at": "2026-12-06T10:00:00Z", "cached": 1},
        {"at": "2026-12-06T10:00:00Z", "in": 0, "cached": 0},
    ])
    now = "2026-12-06T12:00:00Z"

    one_day = MODULE.summarise(MODULE.read_lines(path), "24h", now)
    two_days = MODULE.summarise(MODULE.read_lines(path), "2d", now)
    no_window = MODULE.summarise(MODULE.read_lines(path), None, now)

    assert [(row["to"], row["input"]) for row in one_day["rows"]] == [
        ("a", 10)
    ]
    assert {row["to"] for row in two_days["rows"]} == {"a", "b"}
    assert "c" in {row["to"] for row in no_window["rows"]}
    assert one_day["skipped"] == 3


def test_cli_json_and_low_share(tmp_path: Path) -> None:
    path = tmp_path / "pieces.jsonl"
    records = [
        {"to": "slow", "model": "m", "in": 100, "cached": 10,
         "session": f"s{i}"}
        for i in range(5)
    ]
    write_log(path, records)
    completed = subprocess.run(
        [sys.executable, str(SCRIPT), "--log", str(path), "--low", "30",
         "--json"],
        check=True, capture_output=True, text=True,
    )
    payload = json.loads(completed.stdout)
    assert payload["rows"][0]["share"] == 10.0
    assert payload["rows"][0]["first_share"] == 10.0
    assert payload["rows"][0]["resumed_share"] == "-"
    assert payload["low"] == payload["rows"]
    assert payload["skipped"] == 0


def test_missing_log_returns_two(tmp_path: Path) -> None:
    completed = subprocess.run(
        [sys.executable, str(SCRIPT), "--log", str(tmp_path / "missing")],
        capture_output=True, text=True,
    )
    assert completed.returncode == 2
    assert len(completed.stderr.strip().splitlines()) == 1


def test_reused_id_is_scoped_to_worker_and_model() -> None:
    records = [
        dict(to=worker, model=model, session="same", cached=cached, **{"in": 100})
        for worker, model, cached in [("a", "x", 0), ("a", "x", 60),
                                      ("b", "x", 25), ("a", "y", 40)]
    ]
    rows = MODULE.summarise(records, None, None)["rows"]
    actual = {(r["to"], r["model"]): (r["first_share"], r["resumed_share"]) for r in rows}
    assert actual == {("a", "x"): (0, 60), ("b", "x"): (25, "-"), ("a", "y"): (40, "-")}
