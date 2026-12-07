import importlib.util
import io
import json
from pathlib import Path

import pytest


HOOK = Path(__file__).resolve().parents[1] / "bin" / "claude_usage_hook.py"
spec = importlib.util.spec_from_file_location("claude_usage_hook", HOOK)
hook = importlib.util.module_from_spec(spec)
spec.loader.exec_module(hook)


@pytest.fixture
def transcript(tmp_path):
    path = tmp_path / "transcript.jsonl"
    entries = [
        {"type": "assistant", "message": {"id": "m1", "model": "claude-x", "usage": {
            "input_tokens": 10, "cache_read_input_tokens": 2,
            "cache_creation_input_tokens": 3, "output_tokens": 4}}},
        {"type": "assistant", "message": {"id": "m2", "model": "claude-x", "usage": {
            "input_tokens": 20, "cache_read_input_tokens": 5,
            "cache_creation_input_tokens": 1, "output_tokens": 6}}},
        {"type": "assistant", "message": {"id": "m1", "model": "claude-x", "usage": {
            "input_tokens": 12, "cache_read_input_tokens": 3,
            "cache_creation_input_tokens": 4, "output_tokens": 7}}},
    ]
    path.write_text("".join(json.dumps(item) + "\n" for item in entries), encoding="utf-8")
    return path


def _invoke(monkeypatch, transcript, **extra):
    payload = {"session_id": "session-1", "transcript_path": str(transcript),
               "hook_event_name": "Stop", **extra}
    monkeypatch.setattr(hook.sys, "stdin", io.StringIO(json.dumps(payload)))
    hook.main()


def test_totals_and_delta_only_once(monkeypatch, tmp_path, transcript):
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path))
    _invoke(monkeypatch, transcript)
    _invoke(monkeypatch, transcript)
    rows = [json.loads(line) for line in (tmp_path / "AIAgents" / "usage.jsonl").read_text().splitlines()]
    assert len(rows) == 1
    assert rows[0]["in"] == 45
    assert rows[0]["cached"] == 8
    assert rows[0]["out"] == 13
    assert rows[0]["reasoning"] == 0
    assert rows[0]["total"] == 58
    assert rows[0]["steps"] == 2
    assert rows[0]["model"] == "claude-x"


def test_missing_transcript_is_silent_and_writes_nothing(monkeypatch, tmp_path):
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path))
    missing = tmp_path / "missing.jsonl"
    _invoke(monkeypatch, missing)
    assert not (tmp_path / "AIAgents").exists()
