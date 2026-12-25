"""Activate the tracked queue policy without replacing unrelated settings."""
import json
import os
from pathlib import Path
import tempfile


def install(state):
    policy = Path(__file__).resolve().parents[1] / "config/worker-policy.codex.json"
    data = policy.read_bytes()
    if json.loads(data) != {"allowed": ["cf", "cj"]}:
        raise ValueError("Expected the two Codex worker aliases")
    state.mkdir(parents=True, exist_ok=True)
    target = state / "worker-policy.json"
    if target.exists():
        if json.loads(target.read_bytes()) != json.loads(data):
            raise ValueError("Existing custom policy needs reconciliation")
        return target
    with tempfile.NamedTemporaryFile(dir=state, delete=False) as stream:
        stream.write(data)
    tmp = Path(stream.name)
    try:
        os.link(tmp, target)
    finally:
        tmp.unlink()
    return target


if __name__ == "__main__":
    installed = install(Path(os.environ["LOCALAPPDATA"]) / "AIAgents")
    print(installed.read_text(encoding="utf-8").strip())
