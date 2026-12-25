"""Accept a QC review only while its receipt and reviewed inputs stay stable."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import re
from pathlib import Path
from typing import Any


class ReviewAcceptanceError(RuntimeError):
    """A review could not be validated as one stable acceptance snapshot."""

    def __init__(self, message: str, *, stdout=b"", stderr=b"", returncode=None):
        super().__init__(message)
        self.stdout = stdout
        self.stderr = stderr
        self.returncode = returncode


_SAFE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\Z", re.ASCII)
_SHA256 = re.compile(r"[0-9a-f]{64}\Z", re.ASCII)


def _digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _load_trusted(name: str):
    sibling = Path(__file__).with_name(name)
    if sibling.is_symlink():
        raise ReviewAcceptanceError(f"trusted sibling helper is missing or unsafe: {name}")
    path = sibling.resolve(strict=True)
    if not path.is_file() or path.parent != Path(__file__).resolve().parent:
        raise ReviewAcceptanceError(f"trusted sibling helper is missing or unsafe: {name}")
    spec = importlib.util.spec_from_file_location(f"_trusted_{path.stem.replace('-', '_')}", path)
    if spec is None or spec.loader is None:
        raise ReviewAcceptanceError(f"cannot load trusted sibling helper: {name}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _read(path: Path, label: str) -> bytes:
    try:
        return path.read_bytes()
    except OSError as exc:
        raise ReviewAcceptanceError(f"cannot read {label}: {exc}") from exc


def _parse(data: bytes, label: str) -> Any:
    try:
        return json.loads(data.decode("utf-8-sig"))
    except (UnicodeError, json.JSONDecodeError) as exc:
        raise ReviewAcceptanceError(f"{label} is not valid UTF-8 JSON: {exc}") from exc


def _wrap(error: BaseException) -> ReviewAcceptanceError:
    wrapped = ReviewAcceptanceError(
        str(error), stdout=getattr(error, "stdout", b""),
        stderr=getattr(error, "stderr", b""), returncode=getattr(error, "returncode", None),
    )
    wrapped.__cause__ = error
    return wrapped


def validate_review(queue, piece_id, *, config_path, state="done", require_git=True,
                    pwsh_executable=None) -> dict:
    """Validate static receipt bindings, Git identity, and a regenerated full pack."""
    if not isinstance(piece_id, str) or not _SAFE_ID.fullmatch(piece_id) or piece_id in (".", ".."):
        raise ReviewAcceptanceError("piece_id must be a safe single filename")
    if state not in ("done", "accepted"):
        raise ReviewAcceptanceError("state must be 'done' or 'accepted'")

    try:
        queue_path = Path(queue).resolve(strict=True)
        producer_path = queue_path / state / f"{piece_id}.json"
        receipt_path = queue_path / "qc" / piece_id / "ACCEPTANCE.json"
        producer_bytes = _read(producer_path, "producer record")
        receipt_bytes = _read(receipt_path, "acceptance receipt")
        producer = _parse(producer_bytes, "Producer record")
        receipt = _parse(receipt_bytes, "Acceptance receipt")
        if not isinstance(producer, dict) or not isinstance(receipt, dict):
            raise ReviewAcceptanceError("producer record and acceptance receipt must be JSON objects")

        static = _load_trusted("review-receipt.py")
        git = _load_trusted("review-receipt-git.py")
        pack = _load_trusted("review-pack.py")

        validated = static.validate_bindings(queue, piece_id, state=state, config_path=config_path)
        if validated != receipt:
            raise ReviewAcceptanceError("static validator receipt differs from original receipt bytes")
        bound_hash = receipt.get("producer_record_sha256")
        if not isinstance(bound_hash, str) or not _SHA256.fullmatch(bound_hash) or _digest(producer_bytes) != bound_hash:
            raise ReviewAcceptanceError("producer record bytes do not match the receipt")
        snapshot = git.validate_git(receipt, producer, require_git=require_git)
        pack.validate_pack(queue, piece_id, receipt, state=state, pwsh_executable=pwsh_executable)

        final_receipt = static.validate_bindings(queue, piece_id, state=state, config_path=config_path)
        final_producer_bytes = _read(producer_path, "producer record")
        final_receipt_bytes = _read(receipt_path, "acceptance receipt")
        if final_receipt != receipt or final_producer_bytes != producer_bytes or final_receipt_bytes != receipt_bytes:
            raise ReviewAcceptanceError("receipt or producer record changed during pack validation")
        fresh_snapshot = git.validate_git(receipt, producer, require_git=require_git)
        if fresh_snapshot != snapshot:
            raise ReviewAcceptanceError("Git identity changed during pack validation")
        return {"receipt": receipt, "producer": producer, "receipt_sha256": _digest(receipt_bytes)}
    except ReviewAcceptanceError:
        raise
    except Exception as exc:
        raise _wrap(exc)
