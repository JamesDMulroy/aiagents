import re
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
ALLOWLIST = ROOT / "tests" / "private-allowlist.txt"
SKIP_DIRS = {".git", "node_modules", "__pycache__", ".pytest_cache", ".venv"}

PATTERNS = {
    "owner-first-name": r"\b" + "ja" + "mes" + r"\b",
    "company-a": "summit" + "flux",
    "project-b": "bin" + "ho",
    "machine-a": "flash" + "pc",
    "machine-b": r"\b" + "me" + "le" + r"\b",
    "env-name": "prod" + "-2",
    "workers-host": "workers" + r"\.dev",
    "link-local-ip": "169" + r"\.254\.",
    "private-lan-ip": "10" + r"\.66\.",
    "user-profile-path": r"C:\\Users\\ja" + "mes",
    "work-folder": r"[A-Z]:\\Work\\(Summit" + "Flux|Bin" + "ho)",
    "workspaces-folder": r"D:\\Work" + "spaces",
    "keys-folder": r"\.keys[\\/]",
    "name-c": "boon" + "ya",
    "host-provider": "hetz" + "ner",
}
COMPILED = {name: re.compile(p, re.IGNORECASE) for name, p in PATTERNS.items()}


def _git_files():
    try:
        out = subprocess.run(
            ["git", "-c", "safe.directory=*", "ls-files", "-z"],
            cwd=ROOT, capture_output=True, check=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError):
        return None
    return [p for p in out.decode("utf-8", errors="replace").split("\0") if p]


def _walk_files():
    found = []
    for p in ROOT.rglob("*"):
        rel = p.relative_to(ROOT)
        if SKIP_DIRS.intersection(rel.parts):
            continue
        if p.is_file():
            found.append(rel.as_posix())
    return sorted(found)


def list_files():
    """Return (paths, from_git)."""
    files = _git_files()
    if files is not None:
        return files, True
    return _walk_files(), False


def read_allowlist():
    if not ALLOWLIST.is_file():
        return []
    entries = []
    for line in ALLOWLIST.read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            entries.append(line.replace("\\", "/"))
    return entries


def scan(paths, root=ROOT):
    hits = []
    for rel in paths:
        for name, rx in COMPILED.items():
            if rx.search(rel):
                hits.append(f"{rel}:0:{name}")
        full = Path(root) / rel
        if not full.is_file():
            continue
        try:
            text = full.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for lineno, line in enumerate(text.splitlines(), 1):
            for name, rx in COMPILED.items():
                if rx.search(line):
                    hits.append(f"{rel}:{lineno}:{name}")
    return hits


def test_no_private_literals_in_repo():
    files, _ = list_files()
    allowed = set(read_allowlist())
    hits = scan([f for f in files if f not in allowed])
    assert not hits, "private literals found:\n" + "\n".join(hits[:20])


def test_allowlist_has_no_stale_entries():
    files, from_git = list_files()
    tracked = set(files)
    if from_git:
        stale = [e for e in read_allowlist() if e not in tracked]
    else:
        stale = [e for e in read_allowlist() if not (ROOT / e).exists()]
    assert not stale, "allow-list entries that are not files: " + ", ".join(stale)


def test_scanner_catches_planted_string(tmp_path):
    planted = tmp_path / "planted.txt"
    planted.write_text("ok line\nhost is " + "hetz" + "ner here\n", encoding="utf-8")
    clean = tmp_path / "clean.txt"
    clean.write_text("nothing here\n", encoding="utf-8")
    binary = tmp_path / "bin.dat"
    binary.write_bytes(b"\xff\xfe\x00" + b"\x80" * 4)
    hits = scan(["planted.txt", "clean.txt", "bin.dat", "missing.txt"], root=tmp_path)
    assert hits == ["planted.txt:2:host-provider"]
