import json
import sqlite3
import subprocess
import sys
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "bin" / "opencode-session-line.py"


def make_db(db_path, rows):
    connection = sqlite3.connect(db_path)
    connection.execute(
        """CREATE TABLE session_v2 (
            id TEXT, directory TEXT, title TEXT, model TEXT, agent TEXT,
            time_busy INTEGER, time_idle INTEGER, idle_outcome TEXT,
            tokens_input INTEGER, tokens_output INTEGER, tokens_cache_read INTEGER,
            time_created INTEGER, time_updated INTEGER
        )"""
    )
    connection.executemany(
        "INSERT INTO session_v2 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        rows,
    )
    connection.commit()
    connection.close()


def run_helper(db_path, cwd, since_ms):
    result = subprocess.run(
        [sys.executable, "-I", str(SCRIPT), "--db", str(db_path), "--cwd", str(cwd), "--since-ms", str(since_ms)],
        check=True,
        capture_output=True,
        text=True,
    )
    return json.loads(result.stdout)


def test_busy_row_reports_model_busy_and_tokens(tmp_path):
    db_path = tmp_path / "sessions.db"
    cwd = tmp_path / "Project"
    make_db(db_path, [
        ("busy", str(cwd).replace("\\", "/"), "Build", '{"id":"hy4","providerID":"opencode-go"}', "", 30, 20, "", 7, 5, 0, 10, 30),
    ])

    assert run_helper(db_path, cwd, 10) == {
        "id": "busy", "title": "Build", "directory": str(cwd).replace("\\", "/"),
        "model": "hy4", "busy": True, "tokens": 12,
    }


def test_idle_row_reports_not_busy(tmp_path):
    db_path = tmp_path / "sessions.db"
    cwd = tmp_path / "project"
    make_db(db_path, [
        ("idle", str(cwd), "Idle", '{"id":"m1"}', "", 20, 20, "", 2, 3, 0, 10, 20),
    ])

    assert run_helper(db_path, cwd, 10)["busy"] is False


def test_other_cwd_and_old_row_have_no_match(tmp_path):
    db_path = tmp_path / "sessions.db"
    cwd = tmp_path / "project"
    make_db(db_path, [
        ("other", str(tmp_path / "other"), "Other", '{"id":"m1"}', "", 1, 0, "", 1, 1, 0, 20, 20),
        ("old", str(cwd), "Old", '{"id":"m1"}', "", 1, 0, "", 1, 1, 0, 5, 5),
    ])

    assert run_helper(db_path, cwd, 10) == {}


def test_newest_created_row_wins(tmp_path):
    db_path = tmp_path / "sessions.db"
    cwd = tmp_path / "project"
    directory = str(cwd).replace("\\", "/")
    make_db(db_path, [
        ("older", directory, "Older", '{"id":"m1"}', "", 1, 1, "", 1, 1, 0, 20, 20),
        ("newer", directory.upper(), "Newer", '{"id":"m2"}', "", 3, None, "", 4, 6, 0, 30, 30),
    ])

    assert run_helper(db_path, cwd, 10)["id"] == "newer"
