"""Contract tests for the optional browser review box of the item board updater."""

import importlib.util
import sys
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
BOARD_MODULE = ROOT / "bin" / "item-board.py"
BROWSER_LABEL = "Browser reviewer checked pages and wording"
ROWS = [
    ("worked", "Production built it"),
    ("qc", "QC verified it"),
    ("browser", BROWSER_LABEL),
    ("pushed", "Pusher pushed it"),
    ("verified", "Verifier verified Git and applicable live site"),
]
OTHER_ITEM = b"### B-02\nuntouched line\r\n- [ ] keep me\n"


def _stages(**overrides):
    stages = {key: False for key, _ in ROWS}
    stages.update(overrides)
    return stages


@pytest.fixture
def board():
    name = "item_board_browser_under_test"
    spec = importlib.util.spec_from_file_location(name, BOARD_MODULE)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def _board_bytes(with_browser_row=True):
    rows = ["### A-17"]
    rows.extend(
        f"- [ ] {label}" for key, label in ROWS if with_browser_row or key != "browser"
    )
    return b"# Board\n\n" + ("\n".join(rows) + "\n\n").encode("utf-8") + OTHER_ITEM


def _write(tmp_path, data):
    path = tmp_path / "board.md"
    path.write_bytes(data)
    return path


def _marks(path):
    marks = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        for key, label in ROWS:
            if line.endswith(label):
                marks[key] = line[3] == "x"
    return marks


def test_browser_key_marks_exactly_requested_boxes(board, tmp_path):
    path = _write(tmp_path, _board_bytes())
    stages = _stages(worked=True, qc=True, browser=True)

    assert board.update_item_board(path, "A-17", stages) is True
    assert _marks(path) == stages
    assert board.update_item_board(path, "A-17", stages) is False
    assert _marks(path) == stages


def test_browser_requires_qc(board, tmp_path):
    original = _board_bytes()
    path = _write(tmp_path, original)

    with pytest.raises(ValueError, match="browser review cannot be marked complete before QC"):
        board.update_item_board(path, "A-17", _stages(worked=True, browser=True))
    assert path.read_bytes() == original


def test_push_requires_browser_when_key_present(board, tmp_path):
    original = _board_bytes()
    path = _write(tmp_path, original)

    with pytest.raises(ValueError, match="push cannot be marked complete before browser review"):
        board.update_item_board(path, "A-17", _stages(worked=True, qc=True, pushed=True))
    assert path.read_bytes() == original


def test_full_chain_with_browser(board, tmp_path):
    path = _write(tmp_path, _board_bytes())
    stages = _stages(worked=True, qc=True, browser=True, pushed=True, verified=True)

    assert board.update_item_board(path, "A-17", stages) is True
    assert _marks(path) == stages


def test_missing_browser_row_raises_when_key_given(board, tmp_path):
    path = _write(tmp_path, _board_bytes(with_browser_row=False))

    with pytest.raises(ValueError, match=f"expected exactly one '{BROWSER_LABEL}' row for item"):
        board.update_item_board(path, "A-17", _stages())


def test_duplicate_browser_row_raises_when_key_given(board, tmp_path):
    data = _board_bytes().replace(
        b"\n\n### B-02", f"\n- [ ] {BROWSER_LABEL}\n\n### B-02".encode()
    )
    path = _write(tmp_path, data)

    with pytest.raises(ValueError, match="expected exactly one"):
        board.update_item_board(path, "A-17", _stages())


def test_without_key_browser_row_is_untouched(board, tmp_path):
    path = _write(tmp_path, _board_bytes())
    four = {"worked": True, "qc": True, "pushed": True, "verified": False}

    assert board.update_item_board(path, "A-17", four) is True
    assert _marks(path) == _stages(worked=True, qc=True, pushed=True)
    assert board.update_item_board(path, "A-17", four) is False

    with pytest.raises(ValueError, match="verification cannot be marked complete before push"):
        board.update_item_board(
            path, "A-17", {"worked": True, "qc": True, "pushed": False, "verified": True}
        )


def test_four_key_mode_works_without_browser_row(board, tmp_path):
    path = _write(tmp_path, _board_bytes(with_browser_row=False))
    four = {"worked": True, "qc": False, "pushed": False, "verified": False}

    assert board.update_item_board(path, "A-17", four) is True


def test_non_bool_browser_value_raises(board, tmp_path):
    path = _write(tmp_path, _board_bytes())

    for value in (0, 1, "true", None):
        with pytest.raises(ValueError):
            board.update_item_board(path, "A-17", _stages(browser=value))


def test_other_key_sets_still_raise(board, tmp_path):
    path = _write(tmp_path, _board_bytes())

    with pytest.raises(ValueError, match="stages must contain exactly"):
        board.update_item_board(path, "A-17", {"worked": True, "qc": False, "browser": False})
    with pytest.raises(ValueError, match="stages must contain exactly"):
        board.update_item_board(path, "A-17", dict(_stages(), extra=False))


def test_other_item_is_byte_identical(board, tmp_path):
    path = _write(tmp_path, _board_bytes())

    board.update_item_board(
        path, "A-17", _stages(worked=True, qc=True, browser=True, pushed=True)
    )
    assert path.read_bytes().endswith(OTHER_ITEM)
    assert path.read_bytes().startswith(b"# Board\n\n### A-17\n")
