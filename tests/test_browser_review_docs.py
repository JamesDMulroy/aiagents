"""Tests that the browser-review user guide is true to bin/browser-review.py; covers: 0.P13."""
import json
import re
import shlex
import subprocess
import sys
from pathlib import Path

from test_no_private_literals import COMPILED

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "bin" / "browser-review.py"
GUIDE = ROOT / "docs" / "BROWSER-REVIEW.md"


def script_text():
    return SCRIPT.read_text(encoding="utf-8")


def guide_text():
    return GUIDE.read_text(encoding="utf-8")


def guide_block(tag):
    blocks = re.findall(r"^```" + re.escape(tag) + r"\n(.*?)^```", guide_text(), re.M | re.S)
    assert len(blocks) == 1, f"expected exactly one {tag} block in the guide"
    return blocks[0]


def run_command(input_text):
    command = guide_block("bash")
    match = re.search(r"\s*<\s*\S+\s*$", command)
    assert match, "the guide command must end by reading an input file with <"
    args = shlex.split(command[: match.start()])
    assert args[0] == "python3" and args[1] == "-c"
    return subprocess.run(
        [sys.executable] + args[1:], input=input_text, capture_output=True, text=True, cwd=ROOT
    )


def run_ok(input_text):
    result = run_command(input_text)
    assert result.returncode == 0, result.stderr
    assert result.stderr == ""
    return json.loads(result.stdout)


def script_literals():
    return set(re.findall(r'"([^"\n]+)"', script_text()))


def test_script_command_line_is_the_one_the_guide_describes():
    text = script_text()
    options = re.findall(r'add_argument\(\s*"(-[-a-z]+)"', text)
    subcommands = re.findall(r'add_parser\(\s*"([^"]+)"', text)
    assert subcommands == ["gate"]
    assert sorted(options) == ["--acceptance", "--json", "--receipt", "--record"]
    guide = guide_text()
    assert "## The command line" in guide
    assert "no command line" not in guide.lower()
    assert "Exit codes: 0 the piece may pass, 3 held, 2 the input could not be assessed" in guide


def test_every_option_and_subcommand_in_script_is_in_guide():
    text = script_text()
    guide = guide_text()
    names = re.findall(r'add_argument\(\s*"(-[-a-z]+)"', text)
    names += re.findall(r'add_parser\(\s*"([^"]+)"', text)
    for name in names:
        assert f"`{name}" in guide, name


def test_every_state_and_reason_string_is_in_guide():
    guide = guide_text()
    literals = script_literals()
    reasons = {s for s in literals if s.startswith("browser-review-") or s == "qc-not-accepted"}
    states = {s for s in literals if s in {"held", "ready", "missing", "not-required", "invalid", "accepted", "rejected"}}
    assert len(reasons) == 9, reasons
    assert len(states) == 7, states
    for word in sorted(reasons | states):
        assert f"`{word}`" in guide, word


def test_every_allowed_value_and_field_is_in_guide():
    guide = guide_text()
    literals = script_literals()
    for word in ("page", "ui", "user-facing-text", "backend", "external-browser", "accept", "reject"):
        assert word in literals, word
        assert f"`{word}`" in guide, word
    for field in ("id", "artifact_sha256", "classifications", "qc_state", "piece_id", "reviewer", "verdict", "evidence",
                  "state", "browser_review", "reasons", "required"):
        assert field in literals, field
        assert f"`{field}`" in guide, field


def test_every_error_message_is_in_guide():
    guide = guide_text()
    messages = re.findall(r'ValueError\(\s*"([^"]+)"', script_text())
    messages = sorted(set(messages))
    assert len(messages) >= 4, messages
    for message in messages:
        assert message in guide, message


def test_ready_example_is_real():
    data = json.loads(guide_block("ready-input"))
    expected = json.loads(guide_block("ready-output"))
    assert run_ok(json.dumps(data)) == expected
    assert expected["state"] == "ready" and expected["reasons"] == []


def test_held_example_is_real():
    data = json.loads(guide_block("held-input"))
    expected = json.loads(guide_block("held-output"))
    assert run_ok(json.dumps(data)) == expected
    assert expected["state"] == "held" and expected["reasons"]


def test_example_input_file_text_runs_as_written():
    assert run_ok(guide_block("ready-input"))["state"] == "ready"
    assert run_ok(guide_block("held-input"))["state"] == "held"


def test_malformed_piece_stops_with_value_error():
    data = {"piece": {"id": "", "artifact_sha256": "a" * 64, "classifications": ["ui"]}}
    result = run_command(json.dumps(data))
    assert result.returncode == 1
    assert "ValueError: piece.id must be a nonempty string" in result.stderr
    assert result.stdout == ""
    assert "ValueError" in guide_text()


def test_no_guide_line_is_longer_than_160_characters():
    for number, line in enumerate(guide_text().splitlines(), 1):
        assert len(line) <= 160, f"line {number} has {len(line)} characters"


def test_guide_has_no_ipv4_address_and_no_forbidden_words():
    guide = guide_text()
    assert re.search(r"\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b", guide) is None
    for label, pattern in COMPILED.items():
        assert not pattern.search(guide), label
