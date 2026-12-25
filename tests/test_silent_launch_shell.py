import re
from pathlib import Path


ROOT = Path(__file__).parents[1]
EXTENSIONS = {".sh", ".cmd", ".bat", ".vbs"}
ALLOW: dict[tuple[str, str], str] = {}


def _is_comment(line: str, suffix: str) -> bool:
    stripped = line.lstrip()
    if suffix == ".sh":
        return stripped.startswith("#")
    if suffix in {".cmd", ".bat"}:
        return stripped.upper().startswith(("REM", "::"))
    return stripped.startswith("'")


def _command_word(line: str, command: str) -> bool:
    escaped = re.escape(command)
    return re.search(
        rf"(?:^|[;&|]\s*|@\s*){escaped}(?:\.exe)?\b", line, re.IGNORECASE
    ) is not None


def _files(root: Path):
    for folder_name in ("bin", "src", "tools", "lib", "statusline"):
        folder = root / folder_name
        if folder.is_dir():
            yield from (path for path in folder.rglob("*") if path.suffix.lower() in EXTENSIONS)
    yield from (path for path in root.iterdir() if path.is_file() and path.suffix.lower() in EXTENSIONS)


def find_hits(root: Path) -> list[tuple[str, int, str, str]]:
    """Return hits sorted by file name, line number, then rule name."""
    hits = []
    for path in _files(root):
        suffix = path.suffix.lower()
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except (OSError, UnicodeError):
            continue
        relative = path.relative_to(root).as_posix()
        for line_number, line in enumerate(lines, 1):
            stripped = line.strip()
            if not stripped or _is_comment(line, suffix):
                continue
            letter = None
            if suffix in {".cmd", ".bat"} and re.match(r"\s*@?start\b", line, re.IGNORECASE):
                letter = "a"
            elif re.search(r"\bcmd(?:\.exe)?\b[^\r\n]*\s/[ck]\s+start\b", line, re.IGNORECASE):
                letter = "a"
            elif _command_word(line, "wt"):
                letter = "b"
            elif _command_word(line, "explorer") or _command_word(line, "xdg-open"):
                letter = "c"
            elif suffix == ".vbs" and ".run" in line.lower() and not re.search(
                r",\s*0\s*(?:,|$)", line
            ):
                letter = "d"
            elif suffix == ".vbs" and (re.search(r"\.exec\s*\(", line, re.IGNORECASE) or "shellexecute" in line.lower()):
                letter = "e"
            if letter is not None:
                hits.append((relative, line_number, letter, stripped[:80]))
    return sorted(hits, key=lambda hit: (hit[0], hit[1], hit[2]))


def test_real_tree_has_no_unallowed_hits():
    assert not [hit for hit in find_hits(ROOT) if (hit[0], hit[2]) not in ALLOW]


def test_allow_list_has_no_stale_entries():
    actual = {(path, letter) for path, _line, letter, _statement in find_hits(ROOT)}
    assert set(ALLOW) <= actual


def test_find_hits_detects_shell_rules(tmp_path):
    samples = {
        "sample.bat": 'cmd /c start "" x.txt\n',
        "sample.sh": "wt.exe new-tab\n",
        "sample.cmd": "explorer .\n",
        "sample.vbs": 'CreateObject("WScript.Shell").Run "x", 1, True\n',
        "zero.vbs": 'CreateObject("WScript.Shell").Run "x", 0, True\n',
        "comment.bat": "REM start x\n",
    }
    for name, source in samples.items():
        (tmp_path / name).write_text(source, encoding="utf-8")
    hits = find_hits(tmp_path)
    assert [(hit[0], hit[2]) for hit in hits] == [
        ("sample.bat", "a"),
        ("sample.cmd", "c"),
        ("sample.sh", "b"),
        ("sample.vbs", "d"),
    ]
