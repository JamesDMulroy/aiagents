from pathlib import Path
import re


ROOT = Path(__file__).parents[1]
COMMANDS = {
    "add",
    "import",
    "work",
    "status",
    "events",
    "review",
    "accept",
    "reject",
    "release",
    "remove",
    "stop",
    "watch",
    "pack",
}


def test_queue_command_allowlist_and_documented_invocations():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    docs = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    validate_set = re.search(
        r"\[ValidateSet\((?P<values>[^)]*)\)\]", script, re.DOTALL
    )
    assert validate_set, "queue.ps1 must define a ValidateSet for Command"
    allowed = set(re.findall(r"'([^']+)'", validate_set.group("values")))
    assert allowed == COMMANDS

    for command in COMMANDS:
        assert re.search(
            rf"^pwsh\s+-File\s+[^\r\n`]+\s+{re.escape(command)}\s+-Queue\b",
            docs,
            re.MULTILINE,
        ), f"QUEUE.md must document an invocation for {command}"
