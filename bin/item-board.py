"""Safely update the four validated status markers in an item board."""

from __future__ import annotations

import importlib.util
import os
import re
import stat
import tempfile
import time
from collections.abc import Mapping
from pathlib import Path


_STAGE_LABELS = {
    "worked": "Production built it",
    "qc": "QC verified it",
    "pushed": "Pusher pushed it",
    "verified": "Verifier verified Git and applicable live site",
}
DEFAULT_BROWSER_LABEL = "Browser reviewer checked pages and wording"


def browser_label() -> str:
    return os.environ.get("AIA_BROWSER_LABEL") or DEFAULT_BROWSER_LABEL


_FLEET_LOCK_PATH = Path(__file__).with_name("fleet-lock.py")
_lock_spec = importlib.util.spec_from_file_location("_item_board_fleet_lock", _FLEET_LOCK_PATH)
if _lock_spec is None or _lock_spec.loader is None:
    raise ImportError(f"Cannot load fleet lock helper at {_FLEET_LOCK_PATH}")
_lock_module = importlib.util.module_from_spec(_lock_spec)
_lock_spec.loader.exec_module(_lock_module)


def _checked_stages(
    stages: Mapping[str, bool], labels: Mapping[str, str] | None = None
) -> dict[str, bool]:
    if labels is not None:
        if not isinstance(stages, Mapping) or set(stages) != set(labels):
            raise ValueError("stages keys must match labels keys")
        result = dict(stages)
        if any(type(value) is not bool for value in result.values()):
            raise ValueError("stage values must be literal booleans")
        return result
    base = set(_STAGE_LABELS)
    if not isinstance(stages, Mapping) or set(stages) not in (base, base | {"browser"}):
        raise ValueError(
            "stages must contain exactly worked, qc, pushed, and verified, "
            "and optionally browser"
        )
    result = dict(stages)
    if any(type(value) is not bool for value in result.values()):
        raise ValueError("stage values must be literal booleans")
    if result["qc"] and not result["worked"]:
        raise ValueError("QC cannot be marked complete before production work")
    if result.get("browser") and not result["qc"]:
        raise ValueError("browser review cannot be marked complete before QC")
    if result["pushed"] and result.get("browser") is False:
        raise ValueError("push cannot be marked complete before browser review")
    if result["pushed"] and not result["qc"]:
        raise ValueError("push cannot be marked complete before QC")
    if result["verified"] and not result["pushed"]:
        raise ValueError("verification cannot be marked complete before push")
    return result


def _line_body(line: bytes) -> bytes:
    if line.endswith(b"\r\n"):
        return line[:-2]
    if line.endswith((b"\r", b"\n")):
        return line[:-1]
    return line


def _is_reparse_point(info: os.stat_result) -> bool:
    reparse_attribute = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)
    return stat.S_ISLNK(info.st_mode) or bool(
        getattr(info, "st_file_attributes", 0) & reparse_attribute
    )


def _changed_content(
    data: bytes,
    item_id: str,
    stages: Mapping[str, bool],
    labels: Mapping[str, str] | None = None,
) -> bytes:
    try:
        data.decode("utf-8")
        item_bytes = item_id.encode("utf-8")
    except (UnicodeDecodeError, UnicodeEncodeError) as error:
        raise ValueError("board and item ID must be valid UTF-8") from error

    lines = data.splitlines(keepends=True)
    heading = b"### " + item_bytes
    headings = [index for index, line in enumerate(lines) if _line_body(line) == heading]
    if len(headings) != 1:
        raise ValueError(f"expected exactly one heading for item {item_id!r}")

    start = headings[0]
    end = next(
        (index for index in range(start + 1, len(lines))
         if _line_body(lines[index]).startswith(b"### ")),
        len(lines),
    )
    section_lines = lines[start + 1:end]
    replacements: dict[int, tuple[bytes, bytes]] = {}
    if labels is None:
        row_labels = dict(_STAGE_LABELS)
        if "browser" in stages:
            row_labels["browser"] = browser_label()
    else:
        row_labels = labels
    for key, label in row_labels.items():
        label_bytes = label.encode("utf-8")
        occurrences = [
            (offset, _line_body(line))
            for offset, line in enumerate(section_lines)
            if label_bytes in _line_body(line)
        ]
        if len(occurrences) != 1:
            raise ValueError(f"expected exactly one {label!r} row for item {item_id!r}")
        offset, body = occurrences[0]
        pattern = re.compile(
            rb"^(?P<prefix>\s*[-*]\s+)\[(?P<mark> |x)\](?P<middle>\s+)"
            + re.escape(label_bytes)
            + rb"(?P<tail>\s*)$"
        )
        match = pattern.fullmatch(body)
        if match is None:
            raise ValueError(f"malformed checkbox row for {label!r}")
        new_mark = b"x" if stages[key] else b" "
        if match.group("mark") != new_mark:
            new_body = (
                match.group("prefix") + b"[" + new_mark + b"]"
                + match.group("middle") + label_bytes + match.group("tail")
            )
            replacements[offset] = (body, new_body)

    if not replacements:
        return data

    for offset, (old_body, new_body) in replacements.items():
        absolute = start + 1 + offset
        line = lines[absolute]
        ending = line[len(old_body):]
        lines[absolute] = new_body + ending
    return b"".join(lines)


def update_item_board(
    path: str | Path,
    item_id: str,
    stages: Mapping[str, bool],
    labels: Mapping[str, str] | None = None,
) -> bool:
    """Update an item's status checkboxes under its sibling fleet lock.

    Args:
        path: Board file path.
        item_id: Exact ID in the item's ``### ID`` heading.
        stages: Mapping with exactly ``worked``, ``qc``, ``pushed``, and
            ``verified`` boolean values in cumulative order. These values are
            already validated status inputs; this function only renders them.
        labels: Optional mapping key -> row text. When given, ``stages`` must
            have exactly these keys (literal booleans, no ordering rules) and
            these rows are updated instead of the four default ones.

    Returns:
        ``True`` when the board was atomically changed, otherwise ``False``
        when all four markers already matched.

    Raises:
        ValueError: If stage inputs, the target heading or checkbox rows are
            invalid, or the target is a symlink/reparse point.
        BlockingIOError: If the sibling ``<filename>.lock`` is contended.
        OSError: If reading, synchronizing, or atomically replacing the board
            fails. A failed replacement leaves the original board in place.
    """
    target = Path(path)
    if not isinstance(item_id, str):
        raise ValueError("item_id must be a string")
    checked = _checked_stages(stages, labels)
    lock_path = target.with_name(target.name + ".lock")

    with _lock_module.fleet_lock(lock_path) as acquired:
        if not acquired:
            raise BlockingIOError(f"item board lock is contended: {lock_path}")

        try:
            info = target.lstat()
        except FileNotFoundError as error:
            raise ValueError(f"item board does not exist: {target}") from error
        if _is_reparse_point(info):
            raise ValueError(f"item board must not be a symlink or reparse point: {target}")

        original = target.read_bytes()
        updated = _changed_content(original, item_id, checked, labels)
        if updated == original:
            return False

        temp_path = None
        try:
            descriptor, temp_name = tempfile.mkstemp(
                prefix=f".{target.name}.", suffix=".tmp", dir=os.fspath(target.parent)
            )
            temp_path = Path(temp_name)
            with os.fdopen(descriptor, "wb") as stream:
                stream.write(updated)
                stream.flush()
                os.fsync(stream.fileno())
            os.chmod(temp_path, stat.S_IMODE(info.st_mode))
            for attempt in range(1, 6):
                try:
                    os.replace(temp_path, target)
                    break
                except PermissionError:
                    if attempt == 5:
                        raise
                    time.sleep(0.05 * attempt)
            temp_path = None
            return True
        finally:
            if temp_path is not None:
                try:
                    temp_path.unlink()
                except FileNotFoundError:
                    pass


def set_browser_box(
    path: str | Path,
    item_id: str,
    passed: bool,
    label: str | None = None,
) -> bool:
    """Tick or untick the browser-stage row of an item.

    The row text is ``label``, else ``AIA_BROWSER_LABEL`` when non-empty,
    else ``DEFAULT_BROWSER_LABEL``. Returns whether the board changed.
    """
    if type(passed) is not bool:
        raise ValueError("passed must be a bool")
    if label is None:
        label = browser_label()
    return update_item_board(path, item_id, {"browser": passed}, labels={"browser": label})
