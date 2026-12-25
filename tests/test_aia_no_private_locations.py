"""Shipped scripts read machine-specific locations from settings, never from literals."""
import pathlib
import re

import pytest

ROOT = pathlib.Path(__file__).resolve().parents[1]

# Literals that tie a script to one owner's machines. Values belong in config.json.
FORBIDDEN = [
    re.compile(r"C:[\\/]+Work[\\/]", re.I),
    re.compile(r"\bJa" + r"mes\b"),
    re.compile("summit" + "flux-prod" + "-2"),
    re.compile(r"\b169" + r"\.254\.\d+\.\d+\b"),
    re.compile("/var/lib/" + "sf-agents"),
]

# script -> setting names it must read
CASES = {
    "bin/remote-tunnel-keepalive.ps1": ["remoteHostLink", "tunnelServer"],
    "bin/cc-credit.ps1": ["claudeCreditKeyFile"],
    "bin/leadpc-runner-keepalive.ps1": ["gitCredentialsFile", "tunnelServer", "runnerSpoolDir", "runnerWorkDir",
                                        "runnerCloneBase", "runnerDefaultRepo"],
    "bin/sf-git.py": ["gitCredentialsFile", "gitSshProxyHost", "gitHostUrl", "gitSshUrlTemplate"],
}


@pytest.mark.parametrize("rel", sorted(CASES))
def test_no_private_literals(rel):
    text = (ROOT / rel).read_text(encoding="utf-8")
    hits = [p.pattern for p in FORBIDDEN if p.search(text)]
    assert not hits, f"{rel} still hard-codes: {hits}"


@pytest.mark.parametrize("rel", sorted(CASES))
def test_reads_settings(rel):
    text = (ROOT / rel).read_text(encoding="utf-8")
    missing = [name for name in CASES[rel] if name not in text]
    assert not missing, f"{rel} does not read settings: {missing}"


def test_settings_documented():
    example = (ROOT / "config" / "config.example.json").read_text(encoding="utf-8")
    doc = (ROOT / "docs" / "SETTINGS.md").read_text(encoding="utf-8")
    names = sorted({n for v in CASES.values() for n in v})
    assert not [n for n in names if n not in example], "missing from config.example.json"
    assert not [n for n in names if n not in doc], "missing from docs/SETTINGS.md"


def test_runner_work_dir_default():
    tail = "AIAgents" + chr(92) + "runner"
    script = (ROOT / "bin" / "leadpc-runner-keepalive.ps1").read_text(encoding="utf-8")
    doc = (ROOT / "docs" / "SETTINGS.md").read_bytes().decode("utf-8")
    assert "'" + tail + "'" in script
    assert "%LOCALAPPDATA%" + chr(92) + tail in doc
