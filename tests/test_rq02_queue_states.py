from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_queue_states_are_declared_and_documented():
    states = ("pending", "running", "done", "accepted", "failed", "held")
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    guide = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    declaration = re.search(r"\$States\s*=\s*(.+)", queue_script)
    assert declaration, "$States declaration is missing"
    assert all(re.search(rf"['\"]{state}['\"]", declaration.group(1)) for state in states)
    assert all(state in guide for state in states)
