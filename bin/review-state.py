"""Read-only, deterministic Git and file snapshot helpers for review gates."""

from __future__ import annotations

import hashlib
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path, PurePosixPath
from typing import Iterable


class ReviewStateError(RuntimeError):
    """Raised when a safe repository snapshot cannot be produced."""


def _git(repo: Path, *args: str) -> bytes:
    options = {"capture_output": True, "cwd": str(repo), "check": False}
    if os.name == "nt":
        options["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
    try:
        result = subprocess.run(["git", *args], **options)
    except OSError as exc:
        raise ReviewStateError(f"cannot run git: {exc}") from exc
    if result.returncode:
        detail = result.stderr.decode("utf-8", "replace").strip()
        raise ReviewStateError(f"git {' '.join(args)} failed: {detail}")
    return result.stdout


def _canonical_path(value: str) -> str:
    if not isinstance(value, str) or not value or "\\" in value or "\x00" in value:
        raise ValueError(f"invalid repository path: {value!r}")
    path = PurePosixPath(value)
    if path.is_absolute() or value.startswith("//") or any(p in ("", ".", "..") for p in value.split("/")):
        raise ValueError(f"path must be a canonical relative file path: {value!r}")
    if path.parts and ":" in path.parts[0]:
        raise ValueError(f"ambiguous repository path: {value!r}")
    return path.as_posix()


def snapshot(repo: str | os.PathLike[str], files: Iterable[str]) -> dict:
    """Return a read-only snapshot of Git identity and selected repository files."""
    root = Path(repo).resolve(strict=True)
    if not root.is_dir():
        raise ValueError("repo must be a directory")
    top = _git(root, "rev-parse", "--show-toplevel").decode("utf-8", "strict").rstrip("\r\n")
    git_root = Path(top).resolve(strict=True)
    if git_root != root:
        raise ValueError("repo must be the Git working tree root")

    head = _git(root, "rev-parse", "HEAD").decode("ascii").strip()
    branch_result = _git_symbolic_branch(root)
    branch = branch_result.decode("utf-8", "strict").strip() if branch_result is not None else None

    entries = _git(root, "ls-files", "--stage", "-z")
    staged = []
    for item in entries.split(b"\0"):
        if not item:
            continue
        metadata, sep, name = item.partition(b"\t")
        if not sep:
            raise ReviewStateError("malformed Git index entry")
        mode, oid, stage = metadata.decode("ascii").split(" ")
        if stage != "0":
            raise ReviewStateError("unmerged Git index")
        staged.append((name, mode, oid))
    staged.sort(key=lambda row: row[0])
    index_payload = b"".join(name + b"\0" + mode.encode("ascii") + b"\0" + oid.encode("ascii") + b"\0" for name, mode, oid in staged)
    index_identity = hashlib.sha256(index_payload).hexdigest()

    selected = sorted({_canonical_path(item) for item in files})
    file_state = {}
    for name in selected:
        target = root.joinpath(*name.split("/"))
        # Walk components without following any symlink, including intermediate ones.
        current = root
        unsafe = False
        components = name.split("/")
        for index, component in enumerate(components):
            current = current / component
            is_final = index == len(components) - 1
            is_symlink = current.is_symlink()
            junction_check = getattr(current, "is_junction", None)
            if callable(junction_check):
                is_junction = junction_check()
            elif os.name == "nt":
                # Older Python versions lack Path.is_junction(). A Windows
                # directory reparse point is treated as link-like and rejected
                # for traversal, while a final file symlink remains snapshotable.
                try:
                    component_stat = current.lstat()
                except FileNotFoundError:
                    # The final lstat below records missing paths; don't let
                    # this compatibility check change that result.
                    break
                attrs = getattr(component_stat, "st_file_attributes", 0)
                reparse = getattr(__import__("stat"), "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)
                directory = getattr(__import__("stat"), "S_ISDIR")(component_stat.st_mode)
                is_junction = bool(attrs & reparse) and directory and not is_symlink
            else:
                is_junction = False
            if is_symlink or is_junction:
                unsafe = not (is_final and is_symlink)
                break
        if unsafe:
            raise ValueError(f"path traverses a symlink or junction: {name!r}")
        try:
            mode = target.lstat().st_mode
        except FileNotFoundError:
            file_state[name] = {"kind": "missing"}
            continue
        if os.path.islink(target):
            content = os.readlink(target)
            raw = os.fsencode(content)
            file_state[name] = {"kind": "symlink", "sha256": hashlib.sha256(raw).hexdigest()}
        elif target.is_file():
            digest = hashlib.sha256()
            with target.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            executable = bool(mode & 0o111) if os.name != "nt" else False
            file_state[name] = {
                "kind": "file",
                "sha256": digest.hexdigest(),
                "executable": executable,
            }
        else:
            raise ValueError(f"path is not a file: {name!r}")

    return {"head": head, "branch": branch, "index": index_identity, "files": file_state}


def _git_symbolic_branch(root: Path) -> bytes | None:
    options = {"capture_output": True, "cwd": str(root), "check": False}
    if os.name == "nt":
        options["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
    try:
        result = subprocess.run(["git", "symbolic-ref", "--quiet", "--short", "HEAD"], **options)
    except OSError as exc:
        raise ReviewStateError(f"cannot run git: {exc}") from exc
    if result.returncode == 0:
        return result.stdout
    if result.returncode == 1:
        return None
    detail = result.stderr.decode("utf-8", "replace").strip()
    raise ReviewStateError(f"git symbolic-ref --quiet --short HEAD failed: {detail}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Print a read-only Git review snapshot as JSON.")
    parser.add_argument("--repo", required=True, help="Git working tree root")
    parser.add_argument("--files-json", required=True, help="JSON array of repository-relative file paths")
    args = parser.parse_args(argv)
    try:
        files = json.loads(args.files_json)
    except json.JSONDecodeError as exc:
        print(f"invalid --files-json: {exc}", file=sys.stderr)
        return 2
    if not isinstance(files, list) or any(not isinstance(item, str) for item in files):
        print("--files-json must be a JSON array containing only strings", file=sys.stderr)
        return 2
    try:
        result = snapshot(args.repo, files)
    except (ReviewStateError, OSError, ValueError, UnicodeError) as exc:
        print(f"snapshot failed: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(result, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
