import json
import os
import subprocess
import sys
from pathlib import Path


SCRIPT = Path(__file__).parents[1] / "bin" / "harness_use_check.py"
NOW = "2026-12-04T12:00:00+00:00"


def run_check(*args: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        capture_output=True,
        text=True,
        check=False,
        env=env,
    )


def write_ledger(path: Path, records: list[dict[str, str]]) -> None:
    path.write_text("\n".join(json.dumps(record) for record in records) + "\n", encoding="utf-8")


def test_all_expected_workers_used(tmp_path: Path) -> None:
    ledger = tmp_path / "pieces.jsonl"
    write_ledger(ledger, [
        {"at": "2026-12-04T11:00:00+00:00", "to": "alpha"},
        {"at": "2026-12-04T10:00:00+00:00", "to": "beta"},
    ])
    result = run_check(str(ledger), "--expect", "alpha,beta", "--now", NOW)
    assert result.returncode == 0
    assert result.stdout.splitlines() == ["alpha 1", "beta 1", "unused: none"]


def test_old_run_is_unused_and_fails(tmp_path: Path) -> None:
    ledger = tmp_path / "pieces.jsonl"
    write_ledger(ledger, [{"at": "2026-12-04T07:59:59+00:00", "to": "alpha"}])
    result = run_check(str(ledger), "--expect", "alpha", "--now", NOW)
    assert result.returncode == 1
    assert result.stdout.splitlines() == ["alpha 0", "unused: alpha"]


def test_expected_order_is_preserved(tmp_path: Path) -> None:
    ledger = tmp_path / "pieces.jsonl"
    write_ledger(ledger, [
        {"at": "2026-12-04T11:00:00+00:00", "to": "alpha"},
        {"at": "2026-12-04T11:30:00+00:00", "to": "beta"},
    ])
    result = run_check(str(ledger), "--expect", "beta,alpha", "--now", NOW)
    assert result.stdout.splitlines()[:2] == ["beta 1", "alpha 1"]


def test_json_output_matches_counts_and_unused(tmp_path: Path) -> None:
    ledger = tmp_path / "pieces.jsonl"
    write_ledger(ledger, [
        {"at": "2026-12-04T11:00:00+00:00", "to": "alpha"},
        {"at": "2026-12-04T10:30:00+00:00", "to": "alpha"},
    ])
    result = run_check(str(ledger), "--expect", "alpha,beta", "--hours", "2", "--json", "--now", NOW)
    assert result.returncode == 1
    assert json.loads(result.stdout) == {"hours": 2, "counts": {"alpha": 2, "beta": 0}, "unused": ["beta"]}


def test_missing_ledger_marks_every_worker_unused(tmp_path: Path) -> None:
    result = run_check(str(tmp_path / "missing.jsonl"), "--expect", "alpha,beta", "--now", NOW)
    assert result.returncode == 1
    assert result.stdout.splitlines() == ["alpha 0", "beta 0", "unused: alpha,beta"]


def test_explicit_ledger_option_is_used(tmp_path: Path) -> None:
    ledger = tmp_path / "explicit.jsonl"
    write_ledger(ledger, [{"at": "2026-12-04T11:00:00+00:00", "to": "alpha"}])
    env = os.environ.copy()
    env.pop("AIAGENTS_LEDGER", None)
    result = run_check(str(ledger), "--expect", "alpha", "--now", NOW, env=env)
    assert result.returncode == 0


def test_environment_ledger_is_used(tmp_path: Path) -> None:
    ledger = tmp_path / "environment.jsonl"
    write_ledger(ledger, [{"at": "2026-12-04T11:00:00+00:00", "to": "alpha"}])
    env = os.environ.copy()
    env["AIAGENTS_LEDGER"] = str(ledger)
    result = run_check("--expect", "alpha", "--now", NOW, env=env)
    assert result.returncode == 0


def test_missing_ledger_configuration_is_an_error(tmp_path: Path) -> None:
    env = os.environ.copy()
    env.pop("AIAGENTS_LEDGER", None)
    result = run_check("--expect", "alpha", "--now", NOW, env=env)
    assert result.returncode == 2
    assert "ledger" in result.stderr.lower()
    assert "AIAGENTS_LEDGER" in result.stderr


def test_utc_overflow_skips_only_invalid_records(tmp_path):
    ledger = tmp_path / "pieces.jsonl"
    good = {"at": "2026-12-04T11:00:00+00:00", "to": "alpha"}
    write_ledger(ledger, [
        {"at": "0001-01-01T00:00:00+01:00", "to": "alpha"},
        good,
        {"at": "9999-12-31T23:59:59-01:00", "to": "alpha"},
        good,
    ])
    result = run_check(str(ledger), "--expect", "alpha,beta", "--now", NOW, "--json")
    assert result.returncode == 1
    assert json.loads(result.stdout)["counts"] == {"alpha": 2, "beta": 0}
