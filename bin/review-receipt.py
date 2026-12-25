"""Validate the static inputs bound by a QC acceptance receipt.

This module checks current file and configuration bindings. It does not
authenticate a Git snapshot or grant publication authority.
"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import re
from typing import Any


class ReceiptError(ValueError):
    """An acceptance receipt or one of its bound inputs is invalid."""


_SHA256 = re.compile(r"^[0-9a-f]{64}$")


def _fail(message: str) -> None:
    raise ReceiptError(message)


def _read(path: Path, label: str) -> bytes:
    try:
        return path.read_bytes()
    except OSError as exc:
        _fail(f"Cannot read {label} at {path}: {exc}")


def _digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _required_hash(receipt: dict[str, Any], key: str) -> str:
    value = receipt.get(key)
    if not isinstance(value, str) or not _SHA256.fullmatch(value):
        _fail(f"Receipt field {key!r} must be a lowercase SHA-256 digest")
    return value


def _resolved(value: Any, label: str) -> Path:
    if not isinstance(value, str) or not value:
        _fail(f"Receipt field {label!r} must be a nonempty path")
    try:
        return Path(value).resolve(strict=True)
    except (OSError, RuntimeError) as exc:
        _fail(f"Cannot resolve {label} path {value!r}: {exc}")


def _same_path(left: Path, right: Path) -> bool:
    return os.path.normcase(os.path.abspath(left)) == os.path.normcase(os.path.abspath(right))


def _json_bytes(data: bytes, label: str) -> Any:
    try:
        return json.loads(data.decode("utf-8-sig"))
    except (UnicodeError, json.JSONDecodeError) as exc:
        _fail(f"{label} is not valid UTF-8 JSON: {exc}")


def validate_bindings(queue, piece_id, *, state="done", config_path):
    """Return the receipt after verifying it against current static inputs."""
    if not isinstance(piece_id, str) or not piece_id or piece_id in {".", ".."}:
        _fail("piece_id must be a safe single filename")
    if Path(piece_id).name != piece_id or "/" in piece_id or "\\" in piece_id or "\x00" in piece_id:
        _fail("piece_id must be a safe single filename")
    if state not in {"done", "accepted"}:
        _fail("state must be 'done' or 'accepted'")

    try:
        queue_path = Path(queue).resolve(strict=True)
    except (OSError, RuntimeError, TypeError) as exc:
        _fail(f"Cannot resolve queue path {queue!r}: {exc}")
    record_path = queue_path / state / f"{piece_id}.json"
    record_data = _read(record_path, "producer record")
    record = _json_bytes(record_data, "Producer record")
    if not isinstance(record, dict) or record.get("id") != piece_id:
        _fail(f"Producer record at {record_path} does not identify piece {piece_id!r}")

    receipt_path = queue_path / "qc" / piece_id / "ACCEPTANCE.json"
    receipt_data = _read(receipt_path, "acceptance receipt")
    receipt = _json_bytes(receipt_data, "Acceptance receipt")
    if not isinstance(receipt, dict):
        _fail("Acceptance receipt must be a JSON object")

    if receipt.get("schema_version") != 1 or isinstance(receipt.get("schema_version"), bool):
        _fail("Receipt schema_version must be 1")
    if receipt.get("piece_id") != piece_id:
        _fail("Receipt piece_id does not match the requested piece")
    receipt_queue = _resolved(receipt.get("queue"), "queue")
    if not _same_path(receipt_queue, queue_path):
        _fail("Receipt queue does not match the requested queue")

    if _digest(record_data) != _required_hash(receipt, "producer_record_sha256"):
        _fail("Producer record bytes changed since the receipt was created")

    try:
        expected_config = Path(config_path).resolve(strict=True)
    except (OSError, RuntimeError, TypeError) as exc:
        _fail(f"Cannot resolve expected config path {config_path!r}: {exc}")
    receipt_config = _resolved(receipt.get("config"), "config")
    if not _same_path(receipt_config, expected_config):
        _fail("Receipt config path does not match the expected config path")
    config_data = _read(expected_config, "configuration")
    if _digest(config_data) != _required_hash(receipt, "config_sha256"):
        _fail("Configuration bytes changed since the receipt was created")
    config = _json_bytes(config_data, "Configuration")
    if not isinstance(config, dict):
        _fail("Configuration must be a JSON object")
    qc = config.get("qc")
    if not isinstance(qc, dict):
        _fail("Configuration field 'qc' must be an object")
    configured = qc.get("rules", [])
    if configured is None:
        configured = []
    if isinstance(configured, (str, bytes)) or not isinstance(configured, list):
        _fail("Configuration field 'qc.rules' must be an array")

    expected_rules = []
    for item in configured:
        if item is None or (isinstance(item, str) and not item.strip()):
            continue
        if not isinstance(item, str):
            _fail("Each configured QC rule path must be a string, blank, or null")
        candidate = Path(item)
        if not candidate.is_absolute():
            candidate = expected_config.parent / candidate
        try:
            resolved_rule = candidate.resolve(strict=True)
        except (OSError, RuntimeError) as exc:
            _fail(f"Configured QC rule {item!r} is missing or cannot be resolved: {exc}")
        if not resolved_rule.is_file():
            _fail(f"Configured QC rule is not a file: {resolved_rule}")
        expected_rules.append({"path": str(resolved_rule), "sha256": _digest(_read(resolved_rule, "QC rule"))})

    rules = receipt.get("rules")
    if not isinstance(rules, list) or len(rules) != len(expected_rules):
        _fail("Receipt rules do not exactly match configured QC rule paths and bytes")
    # The writer records the path as typed; the same file may differ here only by letter case.
    for entry, expected in zip(rules, expected_rules):
        if not isinstance(entry, dict) or set(entry) != {"path", "sha256"} or not isinstance(entry["path"], str) \
                or entry["sha256"] != expected["sha256"] or not _same_path(Path(entry["path"]), Path(expected["path"])):
            _fail("Receipt rules do not exactly match configured QC rule paths and bytes")
    rules_hash = _digest(json.dumps(rules, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
    if rules_hash != _required_hash(receipt, "rules_sha256"):
        _fail("Receipt rules_sha256 does not match the ordered configured rules")

    evidence_file = receipt_path.parent / "EVIDENCE.md"
    evidence_data = _read(evidence_file, "EVIDENCE.md")
    if _digest(evidence_data) != _required_hash(receipt, "evidence_sha256"):
        _fail("EVIDENCE.md bytes changed since the receipt was created")

    verdict_file = receipt_path.parent / "VERDICT.txt"
    verdict_data = _read(verdict_file, "VERDICT.txt")
    if _digest(verdict_data) != _required_hash(receipt, "verdict_sha256"):
        _fail("VERDICT.txt bytes changed since the receipt was created")
    try:
        verdict_lines = verdict_data.decode("utf-8-sig").splitlines()
    except UnicodeError as exc:
        _fail(f"VERDICT.txt is not valid UTF-8: {exc}")
    if len(verdict_lines) < 2 or verdict_lines[0].strip() != "ACCEPT" or not verdict_lines[1].strip():
        _fail("VERDICT.txt must contain ACCEPT on line 1 and a nonblank reason on line 2")

    return receipt
