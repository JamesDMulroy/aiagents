"""Regenerate and verify the full evidence pack for a queued piece."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess


class ReviewPackError(RuntimeError):
    """Raised when a review pack cannot be safely regenerated or verified."""

    def __init__(self, message, *, stdout=b"", stderr=b"", returncode=None):
        super().__init__(message)
        self.stdout = stdout
        self.stderr = stderr
        self.returncode = returncode


_SAFE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\Z", re.ASCII)
_SHA256 = re.compile(r"[0-9a-fA-F]{64}\Z", re.ASCII)


def _receipt_digest(receipt):
    if not isinstance(receipt, dict):
        raise ReviewPackError("receipt must be a mapping")
    digest = receipt.get("pack_sha256")
    if not isinstance(digest, str) or not _SHA256.fullmatch(digest):
        raise ReviewPackError("receipt has no valid pack_sha256")
    return digest.lower()


def _pwsh_path(override):
    if override is not None:
        if not isinstance(override, (str, os.PathLike)) or not os.fspath(override):
            raise ReviewPackError("pwsh_executable must name an executable")
        return os.fspath(override)
    found = shutil.which("pwsh") or shutil.which("pwsh.exe")
    if not found:
        raise ReviewPackError("PowerShell Core (pwsh) was not found")
    return found


def validate_pack(queue, piece_id, receipt, *, state="done", pwsh_executable=None):
    """Run the trusted queue pack command and compare its exact UTF-8 output hash."""
    expected = _receipt_digest(receipt)
    if not isinstance(piece_id, str) or not _SAFE_ID.fullmatch(piece_id) or piece_id in (".", ".."):
        raise ReviewPackError("piece_id must be a safe single filename")
    if state not in ("done", "accepted"):
        raise ReviewPackError("state must be done or accepted")
    if not isinstance(queue, (str, os.PathLike)):
        raise ReviewPackError("queue must be a path")

    script = Path(__file__).resolve().with_name("queue.ps1")
    if not script.is_file():
        raise ReviewPackError("trusted sibling queue.ps1 is missing")
    args = [
        _pwsh_path(pwsh_executable), "-NoProfile", "-NonInteractive", "-File",
        str(script), "pack", "-Full", "-Queue", os.fspath(queue), "-Id", piece_id,
        "-PackState", state,
    ]
    try:
        result = subprocess.run(
            args, shell=False, capture_output=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
    except (OSError, ValueError) as exc:
        raise ReviewPackError("could not run trusted queue pack command") from exc
    stdout = result.stdout if isinstance(result.stdout, bytes) else b""
    stderr = result.stderr if isinstance(result.stderr, bytes) else b""
    if result.returncode != 0:
        raise ReviewPackError(
            f"queue pack command failed with exit code {result.returncode}",
            stdout=stdout, stderr=stderr, returncode=result.returncode,
        )
    if stderr:
        raise ReviewPackError(
            f"queue pack command wrote to stderr (exit code {result.returncode})",
            stdout=stdout, stderr=stderr, returncode=result.returncode,
        )
    try:
        output = stdout.decode("utf-8", errors="strict")
    except (AttributeError, UnicodeDecodeError) as exc:
        raise ReviewPackError(
            "queue pack output is not valid UTF-8", stdout=stdout,
            stderr=stderr, returncode=result.returncode,
        ) from exc
    pack = output.strip()
    if not pack:
        raise ReviewPackError(
            "queue pack output is blank", stdout=stdout,
            stderr=stderr, returncode=result.returncode,
        )
    actual = hashlib.sha256(pack.encode("utf-8")).hexdigest()
    if actual != expected:
        raise ReviewPackError(
            "queue pack digest does not match receipt", stdout=stdout,
            stderr=stderr, returncode=result.returncode,
        )
    return actual
