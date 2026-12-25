from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_queue_exit_code_gate_comment_documents_all_outcomes():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    guide = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    expected = {
        "0": "pass",
        "1": "failed check",
        "2": "refused or out of quota",
        "3": "stopped at a cap",
    }

    gate_comment = script[script.index("# Gate exit codes:") : script.index("[CmdletBinding")]
    for code, outcome in expected.items():
        assert f"{code} {outcome}" in gate_comment

    check_commands = guide[guide.index("## Check commands") :]
    guide_outcomes = (
        "zero passes",
        "one fails",
        "two is refused or out of quota",
        "three is stopped at a cap",
    )
    for outcome in guide_outcomes:
        assert outcome in check_commands
