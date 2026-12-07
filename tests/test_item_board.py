"""Contract tests for the item board updater."""

import importlib.util
import os
import stat
import sys
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
BOARD_MODULE = ROOT / "bin" / "item-board.py"
FLEET_LOCK_MODULE = ROOT / "bin" / "fleet-lock.py"
LABELS = {
    "worked": "Production built it",
    "qc": "QC verified it",
    "pushed": "Pusher pushed it",
    "verified": "Verifier verified Git and applicable live site",
}
ALL_STAGES = {key: False for key in LABELS}


def _load_module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def board(tmp_path):
    """Load the production module at test time, so its absence is a red test."""
    return _load_module(BOARD_MODULE, "item_board_under_test")


def _section(item_id="A-17", states=None, ending="\n"):
    states = states or ALL_STAGES
    rows = [f"### {item_id}"]
    rows.extend(
        f"- [{'x' if states[key] else ' '}] {label}"
        for key, label in LABELS.items()
    )
    return ending.join(rows) + ending


def _board_bytes(section=None, prefix=b"# Board\n\n", suffix=b"\n### B-02\nuntouched\n"):
    section = section if section is not None else _section().encode("utf-8")
    return prefix + section + suffix


def _write(path, data):
    path.write_bytes(data)
    return path


def test_updates_requested_stages_and_returns_true(board, tmp_path):
    path = _write(tmp_path / "board.md", _board_bytes())
    stages = {"worked": True, "qc": True, "pushed": False, "verified": False}

    assert board.update_item_board(path, "A-17", stages) is True
    content = path.read_text(encoding="utf-8")
    for key, label in LABELS.items():
        assert f"- [{'x' if stages[key] else ' '}] {label}" in content


def test_stages_are_cumulative_and_input_requires_literal_booleans(board, tmp_path):
    path = _write(tmp_path / "board.md", _board_bytes())
    for stages in (
        {"worked": False, "qc": True, "pushed": False, "verified": False},
        {"worked": True, "qc": False, "pushed": True, "verified": False},
        {"worked": True, "qc": True, "pushed": False, "verified": True},
    ):
        with pytest.raises(ValueError):
            board.update_item_board(path, "A-17", stages)
    for value in (0, 1, "true", None):
        invalid = dict(ALL_STAGES, worked=value)
        with pytest.raises(ValueError):
            board.update_item_board(path, "A-17", invalid)


@pytest.mark.parametrize("stages", [{}, {**ALL_STAGES, "extra": False}, {"worked": True}])
def test_rejects_stage_mappings_with_wrong_keys(board, tmp_path, stages):
    path = _write(tmp_path / "board.md", _board_bytes())
    with pytest.raises(ValueError):
        board.update_item_board(path, "A-17", stages)


def test_noop_returns_false_without_rewriting_or_changing_mtime(board, tmp_path):
    path = _write(tmp_path / "board.md", _board_bytes())
    before = (path.read_bytes(), path.stat().st_mtime_ns)

    assert board.update_item_board(path, "A-17", ALL_STAGES) is False
    assert (path.read_bytes(), path.stat().st_mtime_ns) == before


@pytest.mark.parametrize("newline", ["\n", "\r\n"])
@pytest.mark.parametrize("bom", [b"", b"\xef\xbb\xbf"])
def test_preserves_bom_newlines_other_sections_and_mode(board, tmp_path, newline, bom):
    other = f"### B-02{newline}leave [ ] this{newline}".encode("utf-8")
    original = bom + f"# Board{newline}{newline}".encode() + _section(ending=newline).encode() + other
    path = _write(tmp_path / "board.md", original)
    path.chmod(0o640)
    mode = stat.S_IMODE(path.stat().st_mode)
    stages = {"worked": True, "qc": False, "pushed": False, "verified": False}

    assert board.update_item_board(path, "A-17", stages) is True
    changed = path.read_bytes()
    old_marker = f"- [ ] Production built it{newline}".encode("utf-8")
    new_marker = f"- [x] Production built it{newline}".encode("utf-8")
    assert original.count(old_marker) == 1
    assert changed == original.replace(old_marker, new_marker, 1)
    assert stat.S_IMODE(path.stat().st_mode) == mode
    assert changed.count(b"[x]") == 1


@pytest.mark.parametrize("text", [
    "# Board\n",  # missing heading
    "### A-17\n" + "\n".join(f"- [ ] {label}" for label in LABELS.values()) + "\n### A-17\n",  # duplicate heading
    "### A-17\n- [ ] Production built it\n",  # missing labels
    "### A-17\n" + "\n".join(f"- [ ] {label}" for label in LABELS.values()) + "\n- [ ] Production built it\n",  # duplicate label
    "### A-17\n" + "\n".join(
        ("- [?] " if key == "worked" else "- [ ] ") + label
        for key, label in LABELS.items()
    ) + "\n",  # malformed target marker
])
def test_rejects_missing_duplicate_or_malformed_target(board, tmp_path, text):
    path = _write(tmp_path / "board.md", text.encode())
    original = path.read_bytes()
    with pytest.raises(ValueError):
        board.update_item_board(path, "A-17", ALL_STAGES)
    assert path.read_bytes() == original


def test_rejects_symlink_when_supported(board, tmp_path):
    target = _write(tmp_path / "target.md", _board_bytes())
    link = tmp_path / "linked.md"
    link.symlink_to(target)
    original = target.read_bytes()
    with pytest.raises(ValueError):
        board.update_item_board(link, "A-17", {**ALL_STAGES, "worked": True})
    assert link.is_symlink()
    assert target.read_bytes() == original
    assert link.read_bytes() == original


def test_contended_sibling_lock_raises_blocking_io_error(board, tmp_path):
    lock_module = _load_module(FLEET_LOCK_MODULE, "fleet_lock_under_test")
    path = _write(tmp_path / "board.md", _board_bytes())
    lock_path = path.with_name(path.name + ".lock")

    with lock_module.fleet_lock(lock_path) as acquired:
        assert acquired is True
        with pytest.raises(BlockingIOError):
            board.update_item_board(path, "A-17", {**ALL_STAGES, "worked": True})


def test_failed_atomic_replace_preserves_original_and_removes_owned_temp(board, tmp_path, monkeypatch):
    path = _write(tmp_path / "board.md", _board_bytes())
    original = path.read_bytes()

    def fail_replace(source, destination):
        raise OSError("injected replace failure")

    monkeypatch.setattr(os, "replace", fail_replace)
    with pytest.raises(OSError, match="injected replace failure"):
        board.update_item_board(path, "A-17", {**ALL_STAGES, "worked": True})
    assert path.read_bytes() == original
    lock_path = path.with_name(path.name + ".lock")
    assert set(tmp_path.iterdir()) == {path, lock_path}
    with _load_module(FLEET_LOCK_MODULE, "fleet_lock_after_failure").fleet_lock(lock_path) as acquired:
        assert acquired is True
