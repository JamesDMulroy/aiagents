"""Validate the Git identity bound into a QC receipt."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path


class ReceiptGitError(RuntimeError):
    """A receipt's Git identity is missing, malformed, or no longer current."""


_GIT_FIELDS = (
    "git_repo",
    "review_state_script",
    "review_state_sha256",
    "reviewed_git",
)


def _fail(message: str, exc: BaseException | None = None) -> ReceiptGitError:
    error = ReceiptGitError(message)
    if exc is not None:
        error.__cause__ = exc
    return error


def _mapping(value: object, label: str) -> dict:
    if not isinstance(value, dict):
        raise _fail(f"{label} must be an object")
    return value


def validate_git(receipt, producer, *, require_git=True):
    """Return the freshly computed Git snapshot, or None for allowed non-Git work."""
    if not isinstance(require_git, bool):
        raise _fail("require_git must be a boolean")
    receipt = _mapping(receipt, "receipt")
    producer = _mapping(producer, "producer")

    repo_value = producer.get("dir") or producer.get("path")
    if not isinstance(repo_value, str) or not repo_value.strip():
        raise _fail("producer dir/path must identify the repository")
    try:
        repo = Path(repo_value).resolve(strict=True)
        if not repo.is_dir():
            raise ValueError("repository path is not a directory")
        marker = repo / ".git"
        has_git = marker.exists() or marker.is_symlink()
    except (OSError, RuntimeError, ValueError) as exc:
        raise _fail(f"cannot resolve producer repository: {exc}", exc)

    if not has_git:
        if require_git:
            raise _fail("Git identity is required for publication, but producer repository has no .git marker")
        missing = [key for key in _GIT_FIELDS if key not in receipt]
        if missing:
            raise _fail(f"non-Git receipt is missing Git metadata fields: {', '.join(missing)}")
        if any(receipt.get(key) is not None for key in _GIT_FIELDS):
            raise _fail("non-Git receipt must have all four Git metadata fields null")
        return None

    receipt_repo = receipt.get("git_repo")
    if not isinstance(receipt_repo, str) or not receipt_repo.strip():
        raise _fail("receipt git_repo is missing or malformed")
    try:
        bound_repo = Path(receipt_repo).resolve(strict=True)
    except (OSError, RuntimeError, ValueError) as exc:
        raise _fail(f"cannot resolve receipt git_repo: {exc}", exc)
    if bound_repo != repo:
        raise _fail("receipt git_repo does not match producer dir/path")

    files = producer.get("files")
    if not isinstance(files, (list, tuple)) or any(not isinstance(item, str) for item in files):
        raise _fail("producer files must be a list of repository-relative paths")
    selected = [item.replace("\\", "/") for item in files]

    sibling = Path(__file__).with_name("review-state.py")
    supplied = receipt.get("review_state_script")
    if not isinstance(supplied, str) or not supplied.strip():
        raise _fail("receipt review_state_script is missing")
    try:
        trusted = sibling.resolve(strict=True)
        candidate = Path(supplied).resolve(strict=True)
        if candidate != trusted or sibling.is_symlink():
            raise _fail("receipt review_state_script is not the trusted sibling helper")
        if not trusted.is_file():
            raise _fail("trusted sibling review-state.py is not a regular file")
        helper_bytes = trusted.read_bytes()
    except ReceiptGitError:
        raise
    except (OSError, RuntimeError, ValueError) as exc:
        raise _fail(f"cannot read trusted sibling review-state.py: {exc}", exc)

    expected_hash = receipt.get("review_state_sha256")
    actual_hash = hashlib.sha256(helper_bytes).hexdigest()
    if not isinstance(expected_hash, str) or expected_hash.lower() != actual_hash:
        raise _fail("receipt review_state_sha256 does not match trusted review-state.py")

    if "reviewed_git" not in receipt or not isinstance(receipt["reviewed_git"], dict):
        raise _fail("receipt reviewed_git is missing or malformed")

    namespace = {"__name__": "_trusted_review_state", "__file__": str(trusted)}
    try:
        code = compile(helper_bytes, str(trusted), "exec")
        exec(code, namespace)
        snapshot = namespace.get("snapshot")
        if not callable(snapshot):
            raise TypeError("trusted helper does not define snapshot()")
        fresh = snapshot(repo, selected)
    except Exception as exc:
        raise _fail(f"trusted Git snapshot failed: {exc}", exc)

    if not isinstance(fresh, dict) or fresh != receipt["reviewed_git"]:
        raise _fail("Git identity changed since review (HEAD, branch, index, or selected files differ)")
    return fresh
