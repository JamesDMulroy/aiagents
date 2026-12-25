"""Read-only audit of immediate repository homes in a folder."""

from __future__ import annotations

import json
import os
import sys
from pathlib import Path
from typing import Iterable

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "bin"))

from aia_settings import get_setting  # noqa: E402

DEFAULT_SKIP = {"node_modules", "_docs", "_audit", ".tmp"}


def _has_repository(path: Path) -> bool:
    return (path / ".git").exists()


def audit(folder: Path | str, skip: Iterable[str] | None = None) -> dict[str, list[str]]:
    """Classify the visible, immediate subfolders of *folder*.

    A folder is a repo home when it contains ``.git``.  A folder without a
    repository is marked nested when a descendant folder contains ``.git``.
    The audit only reads directory metadata and never invokes git.
    """
    root = Path(folder)
    skipped = set(DEFAULT_SKIP if skip is None else skip)
    with_repo: list[str] = []
    without_repo: list[str] = []
    nested: list[str] = []

    for child in sorted(root.iterdir(), key=lambda item: item.name.lower()):
        if not child.is_dir() or child.name.startswith(".") or child.name in skipped:
            continue
        if _has_repository(child):
            with_repo.append(child.name)
            continue
        without_repo.append(child.name)
        if any(_has_repository(descendant) for descendant in child.rglob("*")):
            nested.append(child.name)

    return {"with_repo": with_repo, "without_repo": without_repo, "nested": nested}


def to_projects(result: dict[str, list[str]], root: str) -> list[dict]:
    """Convert missing, non-nested repositories into push-planner records."""
    base = root.replace("\\", "/").rstrip("/")
    return [
        {
            "name": name,
            "path": f"{base}/{name}",
            "has_git": False,
            "forge_repo_exists": False,
            "branch": "main",
        }
        for name in result.get("without_repo", [])
        if name not in result.get("nested", [])
    ]


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    projects_out: str | None = None
    if "--projects-out" in args:
        option_index = args.index("--projects-out")
        if (args.count("--projects-out") != 1 or option_index + 1 == len(args)
                or not args[option_index + 1].strip()
                or args[option_index + 1].startswith("--")
                or Path(args[option_index + 1]).is_dir()):
            print("--projects-out requires one non-directory output file", file=sys.stderr)
            return 2
        projects_out = args[option_index + 1]
        args = args[:option_index] + args[option_index + 2:]
    folder = args[0] if args else get_setting("workspaceRoot", "")
    if not folder:
        print("usage: repo_home_audit.py <workspace folder> (or set workspaceRoot)", file=sys.stderr)
        return 2
    result = audit(folder)
    if projects_out:
        Path(projects_out).write_text(
            json.dumps(to_projects(result, folder), indent=1), encoding="utf-8"
        )
    print(f"with_repo {len(result['with_repo'])}")
    print(f"without_repo {len(result['without_repo'])}")
    for name in result["without_repo"]:
        if name not in result["nested"]:
            print(f"NO-REPO {name}")
    for name in result["nested"]:
        print(f"NESTED {name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
