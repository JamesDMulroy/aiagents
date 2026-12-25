"""Move a validated review into durable accepted state."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import re
import uuid
from pathlib import Path


class PieceAcceptanceError(RuntimeError):
    """Acceptance could not complete without risking conflicting state."""


_SAFE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\Z", re.ASCII)


def _trusted_validator():
    path = Path(__file__).with_name("review-acceptance.py")
    if path.is_symlink():
        raise PieceAcceptanceError("trusted review validator is unsafe")
    path = path.resolve(strict=True)
    if path.parent != Path(__file__).resolve().parent or not path.is_file():
        raise PieceAcceptanceError("trusted review validator is missing or unsafe")
    spec = importlib.util.spec_from_file_location("_trusted_review_acceptance", path)
    if spec is None or spec.loader is None:
        raise PieceAcceptanceError("cannot load trusted review validator")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _read_json(path: Path, label: str) -> dict:
    try:
        data = path.read_bytes()
        value = json.loads(data.decode("utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as exc:
        raise PieceAcceptanceError(f"cannot read valid {label}: {exc}") from exc
    if not isinstance(value, dict):
        raise PieceAcceptanceError(f"{label} must be a JSON object")
    return value


def _durable_json(path: Path, value: dict, *, exclusive: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    payload = (json.dumps(value, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")
    if exclusive:
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
        fd = os.open(path, flags, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
    else:
        temp = path.with_name(f".{path.name}.{uuid.uuid4().hex}.tmp")
        try:
            with temp.open("xb") as stream:
                stream.write(payload)
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temp, path)
            _fsync_dir(path.parent)
        finally:
            try:
                temp.unlink()
            except FileNotFoundError:
                pass


def _fsync_dir(path: Path) -> None:
    if os.name == "nt":
        return
    fd = os.open(path, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


class _PieceLock:
    """Exclusive lock directory; unknown/stale locks are deliberately preserved."""

    def __init__(self, path: Path):
        self.path = path
        self.owned = False

    def __enter__(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        try:
            self.path.mkdir()
            self.owned = True
        except FileExistsError as exc:
            raise PieceAcceptanceError(f"piece transition lock already exists: {self.path}") from exc
        marker = self.path / "owner.json"
        owner = {"pid": os.getpid()}
        try:
            _durable_json(marker, owner, exclusive=True)
        except BaseException as error:
            try:
                if isinstance(error, FileExistsError):
                    # O_EXCL says this marker predated our write; never remove it.
                    self.path.rmdir()
                    self.owned = False
                else:
                    self._remove_owned_state(owner)
            except BaseException as cleanup_error:
                self._add_cleanup_note(error, cleanup_error)
            raise
        return self

    def __exit__(self, exc_type, exc, tb):
        if self.owned:
            try:
                self._remove_owned_state({"pid": os.getpid()})
            except BaseException as cleanup_error:
                if exc is not None:
                    self._add_cleanup_note(exc, cleanup_error)
                    return False
                raise PieceAcceptanceError(
                    f"could not release owned transition lock: {cleanup_error}"
                ) from cleanup_error
        return False

    def _remove_owned_state(self, owner: dict) -> None:
        marker = self.path / "owner.json"
        if marker.exists():
            expected = (json.dumps(owner, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")
            actual = marker.read_bytes()
            if actual != expected:
                raise PieceAcceptanceError(
                    "owner marker is partial or changed; preserving lock contents"
                )
            marker.unlink()
        self.path.rmdir()
        self.owned = False

    @staticmethod
    def _add_cleanup_note(error: BaseException, cleanup_error: BaseException) -> None:
        note = f"transition lock cleanup also failed: {cleanup_error}"
        if hasattr(error, "add_note"):
            error.add_note(note)
        else:  # pragma: no cover - BaseException.add_note is available on supported Python
            error.__cause__ = cleanup_error


def _producer_digest(validated: dict) -> str:
    # The trusted validator has already compared this receipt binding to the exact
    # producer bytes, so preserve that byte-level digest rather than reserializing JSON.
    return validated["receipt"]["producer_record_sha256"]


def accepted_hash(record):
    """Bind relative paths and bytes without changing the reviewed producer."""
    root = Path(record["dir"]).resolve(strict=True)
    files = record["files"]
    if not isinstance(files, list) or not files:
        raise ValueError("empty artifact scope")
    entries = []
    for name in sorted(files):
        path = (root / name).resolve(strict=True)
        path.relative_to(root)
        entries.append((name, hashlib.sha256(path.read_bytes()).hexdigest()))
    return hashlib.sha256(json.dumps(entries).encode()).hexdigest()


def accept_piece(
    queue: str | os.PathLike[str],
    piece_id: str,
    *,
    config_path: str | os.PathLike[str],
    require_git: bool = True,
    pwsh_executable: str | os.PathLike[str] | None = None,
) -> dict[str, str]:
    """Validate a completed review and atomically record its acceptance."""
    if not isinstance(piece_id, str) or not _SAFE_ID.fullmatch(piece_id) or piece_id in (".", ".."):
        raise PieceAcceptanceError("piece_id must be a safe single filename")
    queue_path = Path(queue).resolve(strict=True)
    if not queue_path.is_dir():
        raise PieceAcceptanceError("queue must be a directory")

    done = queue_path / "done" / f"{piece_id}.json"
    accepted = queue_path / "accepted" / f"{piece_id}.json"
    provenance_path = queue_path / "acceptance" / f"{piece_id}.json"
    intent_path = queue_path / "acceptance" / f".{piece_id}.prepared.json"
    lock_path = queue_path / "locks" / f"{piece_id}.transition"

    with _PieceLock(lock_path):
        done_exists, accepted_exists = done.exists(), accepted.exists()
        if done_exists and accepted_exists:
            # Recover only the interrupted hardlink move created below: both names
            # must identify one inode, and the prepared intent must match validated
            # producer and receipt evidence. Independently created paths conflict.
            if not os.path.samefile(done, accepted) or not intent_path.is_file():
                raise PieceAcceptanceError("conflicting state: both done and accepted producer records exist")
            if done.read_bytes() != accepted.read_bytes():
                raise PieceAcceptanceError("conflicting state: dual producer records differ")
            validated_done = _trusted_validator().validate_review(
                queue_path, piece_id, config_path=config_path, state="done",
                require_git=require_git, pwsh_executable=pwsh_executable,
            )
            recovery_provenance = {
                "id": piece_id,
                "producer_record_sha256": _producer_digest(validated_done),
                "receipt_sha256": validated_done["receipt_sha256"],
                "acceptedHash": accepted_hash(validated_done["producer"]),
                "status": "accepted",
            }
            if _read_json(intent_path, "prepared acceptance intent") != recovery_provenance:
                raise PieceAcceptanceError("prepared intent does not authorize interrupted move recovery")
            if provenance_path.exists() and _read_json(provenance_path, "acceptance provenance") != recovery_provenance:
                raise PieceAcceptanceError("conflicting acceptance provenance prevents interrupted move recovery")
            # The intent plus identical inode proves this API prepared the second name.
            done.unlink()
            _fsync_dir(done.parent)
            done_exists, accepted_exists = False, True

        validator = _trusted_validator()
        current_state = "accepted" if accepted_exists else "done"
        # If a prepared record exists after an interruption, validate authority against the
        # producer currently present before using it to finish the transition.
        validated = validator.validate_review(
            queue_path, piece_id, config_path=config_path, state=current_state,
            require_git=require_git, pwsh_executable=pwsh_executable,
        )
        provenance = {
            "id": piece_id,
            "producer_record_sha256": _producer_digest(validated),
            "receipt_sha256": validated["receipt_sha256"],
            "acceptedHash": accepted_hash(validated["producer"]),
            "status": "accepted",
        }

        # Check durable provenance before moving the producer. A matching record is
        # retained on retry; a different record is never replaced or moved past.
        if provenance_path.exists() and _read_json(provenance_path, "acceptance provenance") != provenance:
            raise PieceAcceptanceError("existing acceptance provenance conflicts with validated evidence")

        if accepted_exists:
            if provenance_path.exists():
                stored = _read_json(provenance_path, "acceptance provenance")
                if stored != provenance:
                    raise PieceAcceptanceError("acceptance provenance does not match validated evidence")
            elif intent_path.exists():
                prepared = _read_json(intent_path, "prepared acceptance intent")
                if prepared != provenance:
                    raise PieceAcceptanceError("prepared intent conflicts with validated evidence")
                _durable_json(provenance_path, provenance, exclusive=True)
                _fsync_dir(provenance_path.parent)
            else:
                raise PieceAcceptanceError("accepted producer record has no durable acceptance provenance")
            if intent_path.exists():
                prepared = _read_json(intent_path, "prepared acceptance intent")
                if prepared != provenance:
                    raise PieceAcceptanceError("prepared intent conflicts with validated evidence")
                intent_path.unlink()
            return provenance

        if not done_exists:
            raise PieceAcceptanceError("no done producer record exists")

        if intent_path.exists() and _read_json(intent_path, "prepared acceptance intent") != provenance:
            # Only done exists here, and any durable provenance already matched above, so a
            # differing intent was left by an attempt that never moved the producer (its
            # review was later replaced). It authorizes nothing: drop it under the piece lock
            # and prepare again from the evidence validated now.
            intent_path.unlink()
            _fsync_dir(intent_path.parent)
        if not intent_path.exists():
            _durable_json(intent_path, provenance, exclusive=True)
            _fsync_dir(intent_path.parent)

        # Recheck authority immediately before the no-overwrite move.
        fresh = validator.validate_review(
            queue_path, piece_id, config_path=config_path, state="done",
            require_git=require_git, pwsh_executable=pwsh_executable,
        )
        if accepted_hash(fresh["producer"]) != provenance["acceptedHash"] or _producer_digest(fresh) != provenance["producer_record_sha256"] or fresh["receipt_sha256"] != provenance["receipt_sha256"]:
            raise PieceAcceptanceError("review evidence changed before acceptance transition")
        if accepted.exists() or not done.exists():
            raise PieceAcceptanceError("producer state changed before acceptance transition")

        accepted.parent.mkdir(parents=True, exist_ok=True)
        # Same-volume hard-link creation is atomic and never replaces an existing
        # destination. The intent makes the brief dual-name interruption recoverable.
        try:
            os.link(done, accepted)
        except FileExistsError as exc:
            raise PieceAcceptanceError("accepted producer destination already exists") from exc
        except OSError as exc:
            raise PieceAcceptanceError(f"cannot atomically create accepted producer record: {exc}") from exc
        _fsync_dir(accepted.parent)
        done.unlink()
        _fsync_dir(done.parent)

        final = validator.validate_review(
            queue_path, piece_id, config_path=config_path, state="accepted",
            require_git=require_git, pwsh_executable=pwsh_executable,
        )
        if accepted_hash(final["producer"]) != provenance["acceptedHash"] or _producer_digest(final) != provenance["producer_record_sha256"] or final["receipt_sha256"] != provenance["receipt_sha256"]:
            raise PieceAcceptanceError("accepted evidence changed during transition; prepared intent retained")
        if provenance_path.exists():
            if _read_json(provenance_path, "acceptance provenance") != provenance:
                raise PieceAcceptanceError(
                    "acceptance provenance changed during final validation; prepared intent retained"
                )
        else:
            try:
                _durable_json(provenance_path, provenance, exclusive=True)
            except FileExistsError as exc:
                # A concurrent writer may create the path after the existence check.
                # Never replace it; accept only an identical record.
                if _read_json(provenance_path, "acceptance provenance") != provenance:
                    raise PieceAcceptanceError(
                        "conflicting acceptance provenance appeared during final write; prepared intent retained"
                    ) from exc
            _fsync_dir(provenance_path.parent)
        intent_path.unlink()
        _fsync_dir(intent_path.parent)
        return provenance


def main(argv: list[str] | None = None) -> int:
    """Expose the validated transition to queue adapters."""
    import argparse
    import sys
    import traceback

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--queue', required=True)
    parser.add_argument('--id', required=True, dest='piece_id')
    parser.add_argument('--config', required=True)
    parser.add_argument('--pwsh')
    parser.add_argument('--allow-non-git', action='store_true',
                        help='Explicitly permit a fully reviewed non-Git producer')
    args = parser.parse_args(argv)
    try:
        provenance = accept_piece(
            args.queue, args.piece_id, config_path=args.config,
            require_git=not args.allow_non_git, pwsh_executable=args.pwsh,
        )
    except Exception as error:
        refusal = isinstance(error, PieceAcceptanceError)
        if refusal or type(error).__name__ == "ReviewAcceptanceError":
            message = str(error).replace("\n", " ").replace("\r", " ")
            print(f"accept-piece: refused: {message}", file=sys.stderr)
            return 1
        traceback.print_exception(error, file=sys.stderr)
        return 1
    print(json.dumps(provenance, sort_keys=True))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
