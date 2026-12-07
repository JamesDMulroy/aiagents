"""Record Claude Code transcript token usage in the shared AIAgents ledger."""

import json
import os
import sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from aia_settings import get_setting  # noqa: E402


def _transcript_totals(path):
    messages = {}
    with open(path, "r", encoding="utf-8") as transcript:
        for line in transcript:
            try:
                entry = json.loads(line)
            except (json.JSONDecodeError, TypeError):
                continue
            message = entry.get("message") if isinstance(entry, dict) else None
            if entry.get("type") != "assistant" or not isinstance(message, dict):
                continue
            usage = message.get("usage")
            message_id = message.get("id")
            if isinstance(usage, dict) and message_id:
                messages[str(message_id)] = (message, usage)

    input_tokens = cached = output_tokens = 0
    models = Counter()
    for message, usage in messages.values():
        read = int(usage.get("cache_read_input_tokens", 0) or 0)
        created = int(usage.get("cache_creation_input_tokens", 0) or 0)
        ordinary = int(usage.get("input_tokens", 0) or 0)
        input_tokens += ordinary + read + created
        cached += read
        output_tokens += int(usage.get("output_tokens", 0) or 0)
        if message.get("model"):
            models[str(message["model"])] += 1
    return {
        "in": input_tokens,
        "cached": cached,
        "out": output_tokens,
        "reasoning": 0,
        "model": models.most_common(1)[0][0] if models else "",
        "steps": len(messages),
    }


def main():
    try:
        event = json.load(sys.stdin)
        transcript = event.get("agent_transcript_path") or event.get("transcript_path")
        if not transcript or not os.path.isfile(transcript):
            return
        totals = _transcript_totals(transcript)
        local_app_data = os.environ.get("LOCALAPPDATA")
        if not local_app_data:
            return
        folder = Path(local_app_data) / "AIAgents"
        folder.mkdir(parents=True, exist_ok=True)
        state_path = folder / "claude-usage-state.json"
        try:
            state = json.loads(state_path.read_text(encoding="utf-8"))
            if not isinstance(state, dict):
                state = {}
        except (OSError, json.JSONDecodeError):
            state = {}

        previous = state.get(str(Path(transcript).resolve()), {})
        if not isinstance(previous, dict):
            previous = {}
        delta = {key: totals[key] - int(previous.get(key, 0) or 0)
                 for key in ("in", "cached", "out", "reasoning", "steps")}
        if not any(delta.values()):
            return

        subagent = bool(event.get("agent_transcript_path"))
        agent_id = event.get("agent_id")
        job = agent_id or event.get("session_id") or ""
        marker = str(get_setting("claudeAltConfigMarker", "")).lower()
        agent = "cbo" if marker and marker in str(transcript).lower() else "cc"
        row = {
            "at": datetime.now(timezone.utc).isoformat(),
            "source": "claude",
            "agent": agent,
            "model": totals["model"],
            "effort": "",
            "role": "subagent" if subagent else "session",
            "job": job,
            "in": delta["in"],
            "cached": delta["cached"],
            "out": delta["out"],
            "reasoning": 0,
            "total": delta["in"] + delta["out"],
            "steps": delta["steps"],
            "secs": None,
            "result": None,
        }
        with (folder / "usage.jsonl").open("a", encoding="utf-8") as ledger:
            ledger.write(json.dumps(row, ensure_ascii=False) + "\n")
        state[str(Path(transcript).resolve())] = totals
        state_path.write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")
    except Exception:
        pass


if __name__ == "__main__":
    main()
