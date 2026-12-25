import json
import os
import re
import shutil
import subprocess
from pathlib import Path
from typing import Iterable, Pattern

import pytest


ROOT = Path(__file__).resolve().parents[1]
PRIVATE_FOLDER_PATTERN = re.compile(r"C:[\\/]+Work\b", re.IGNORECASE)


def tracked_text_files() -> list[Path]:
    git = shutil.which("git")
    if git is None:
        pytest.skip("git is unavailable or this folder is not a git tree")

    result = subprocess.run(
        [git, "ls-files", "-z"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        pytest.skip("git is unavailable or this folder is not a git tree")

    paths = []
    for relative in result.stdout.split("\0"):
        if not relative or relative.startswith("tests/"):
            continue
        path = ROOT / relative
        try:
            path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        paths.append(path)
    return paths


def find_hits(paths: Iterable[Path], pattern: Pattern[str]) -> list[str]:
    hits = []
    for path in paths:
        try:
            relative = path.relative_to(ROOT)
        except ValueError:
            relative = Path(path.name)
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except (UnicodeDecodeError, OSError):
            continue
        for line_number, line in enumerate(lines, 1):
            if pattern.search(line):
                hits.append(f"{relative}:{line_number}")
    return hits


def assert_no_hits(hits: list[str], description: str) -> None:
    if not hits:
        return
    shown = hits[:40]
    message = "\n".join(shown)
    if len(hits) > 40:
        message += f"\n... and {len(hits) - 40} more"
    assert not hits, f"{description}:\n{message}"


def test_no_private_folder_in_any_tracked_file() -> None:
    if (ROOT / "orch").is_dir():
        pytest.skip("the repository-wide privacy scan runs in the exported public tree")
    assert_no_hits(
        find_hits(tracked_text_files(), PRIVATE_FOLDER_PATTERN), "Private work paths found at"
    )


def private_names_pattern() -> Pattern[str] | None:
    words = [word.strip() for word in os.environ.get("AIA_PRIVATE_WORDS", "").split(",")]
    escaped = [re.escape(word) for word in words if word]
    if not escaped:
        return None
    return re.compile(r"\b(?:" + "|".join(escaped) + r")\b", re.IGNORECASE)


def test_no_private_names_in_any_tracked_file() -> None:
    pattern = private_names_pattern()
    if pattern is not None and (ROOT / "orch").is_dir():
        pytest.skip("the repository-wide privacy scan runs in the exported public tree")
    if pattern is None:
        return
    assert_no_hits(find_hits(tracked_text_files(), pattern), "Private names found at")


def test_find_hits_with_private_names(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    clean = tmp_path / "clean.txt"
    hit = tmp_path / "hit.txt"
    clean.write_text("AstraBridgeExtra and OwnerXName are clean.\n", encoding="utf-8")
    hit.write_text("Nothing here.\nOwner is ASTRABRIDGE and Owner.Name.\n", encoding="utf-8")
    monkeypatch.setenv("AIA_PRIVATE_WORDS", " AstraBridge, Owner.Name, ")
    pattern = private_names_pattern()
    assert pattern is not None
    relative = hit.relative_to(ROOT) if hit.is_relative_to(ROOT) else Path(hit.name)
    assert find_hits([clean, hit], pattern) == [f"{relative}:2"]


@pytest.mark.parametrize("value", [None, "", " , "])
def test_private_names_without_words_do_not_scan(
    monkeypatch: pytest.MonkeyPatch, value: str | None
) -> None:
    if value is None:
        monkeypatch.delenv("AIA_PRIVATE_WORDS", raising=False)
    else:
        monkeypatch.setenv("AIA_PRIVATE_WORDS", value)

    def unexpected_scan() -> list[Path]:
        pytest.fail("The tracked tree must not be scanned without private words")

    monkeypatch.setitem(globals(), "tracked_text_files", unexpected_scan)
    test_no_private_names_in_any_tracked_file()


def test_install_script_parses_when_pwsh_is_available() -> None:
    pwsh = shutil.which("pwsh")
    if pwsh is None:
        return

    script = (
        "$tokens = $null; $errors = $null; "
        "[System.Management.Automation.Language.Parser]::ParseFile("
        "$env:AIAGENTS_PARSE_TARGET, [ref]$tokens, [ref]$errors) | Out-Null; "
        "if ($errors.Count) { $errors | ForEach-Object { Write-Error $_ }; exit 1 }"
    )
    environment = dict(os.environ)
    environment["AIAGENTS_PARSE_TARGET"] = str(ROOT / "install.ps1")
    result = subprocess.run(
        [pwsh, "-NoProfile", "-Command", script],
        capture_output=True,
        text=True,
        check=False,
        env=environment,
    )
    assert result.returncode == 0, result.stderr or result.stdout


def test_machine_example_roots_are_strings() -> None:
    config = json.loads((ROOT / "config/machines.example.json").read_text(encoding="utf-8"))
    assert all(isinstance(machine.get("root"), str) for machine in config["machines"].values())


def test_install_help_names_path_environment_variables() -> None:
    help_text = (ROOT / "install.ps1").read_text(encoding="utf-8").split("#>", 1)[0]
    assert "AIAGENTS_LEGACY_JUNCTION" in help_text
    assert "AIAGENTS_SHORTCUT_DIR" in help_text
