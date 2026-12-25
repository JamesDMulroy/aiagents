import os
import re
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
ALLOW_LIST = ROOT / "tests" / "private-defaults-allow.txt"
SCOPE = ["bin", "lib", "docs", "shims", "install.ps1", "AIAgents.psm1"]
MAX_SHOWN = 40

PATTERNS = {
    "fixed-work-drive-path": r"C:[\\/]Work[\\/]",
    "user-profile-path": r"C:[\\/]Users[\\/](?!<|\$|%|Public|Default|you\b|name\b|user\b|example)[A-Za-z0-9._-]+",
    "link-local-address": r"\b169\.254\.\d{1,3}\.\d{1,3}\b",
    "private-10-address": r"\b10\.\d{1,3}\.\d{1,3}\.\d{1,3}\b",
}


def _patterns():
    compiled = [(name, re.compile(p, re.IGNORECASE)) for name, p in PATTERNS.items()]
    extra = os.environ.get("AIA_PRIVATE_PATTERNS_FILE")
    if extra:
        for line in Path(extra).read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#"):
                compiled.append(("extra", re.compile(line, re.IGNORECASE)))
    return compiled


def _tracked_files():
    try:
        out = subprocess.run(
            ["git", "-c", "safe.directory=*", "ls-files", "-z", "--", *SCOPE],
            cwd=ROOT, capture_output=True, check=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError):
        pytest.skip("git is not available or this is not a git checkout")
    return [p for p in out.decode("utf-8", errors="replace").split("\0") if p]


def _read_text(rel):
    try:
        return (ROOT / rel).read_bytes().decode("utf-8")
    except (UnicodeDecodeError, OSError):
        return None


def _hits(rel, patterns):
    text = _read_text(rel)
    if text is None:
        return []
    found = []
    for lineno, line in enumerate(text.splitlines(), 1):
        for name, rx in patterns:
            if rx.search(line):
                found.append(f"{rel}:{lineno}: {name}")
    return found


def _allow_list():
    entries = []
    for line in ALLOW_LIST.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            entries.append(line)
    return entries


def test_no_private_defaults():
    if (ROOT / "orch").is_dir():
        pytest.skip("the repository-wide privacy scan runs in the exported public tree")
    files = _tracked_files()
    allowed = set(_allow_list())
    patterns = _patterns()
    hits = []
    for rel in files:
        if rel not in allowed:
            hits.extend(_hits(rel, patterns))
    assert not hits, f"{len(hits)} private default(s) in published code:\n" + "\n".join(hits[:MAX_SHOWN])


def test_allow_list_has_no_stale_entry():
    _tracked_files()
    patterns = _patterns()
    stale = []
    for rel in _allow_list():
        if not (ROOT / rel).is_file():
            stale.append(f"{rel}: not a file")
        elif not _hits(rel, patterns):
            stale.append(f"{rel}: clean, remove it from the list")
    assert not stale, "stale allow-list entries:\n" + "\n".join(stale)
