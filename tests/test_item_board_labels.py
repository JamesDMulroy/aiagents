import importlib.util
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "item-board.py"
_spec = importlib.util.spec_from_file_location("item_board_under_test", SCRIPT)
item_board = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(item_board)

BOARD = (
    "### X1\n"
    "- [ ] Production built it\n"
    "- [ ] QC verified it\n"
    "- [ ] Pusher pushed it\n"
    "- [ ] Verifier verified Git and applicable live site\n"
    "- [ ] Browser review passed it\n"
)
BROWSER = {"b": "Browser review passed it"}
STANDARD_STAGES = {
    "worked": True,
    "qc": True,
    "pushed": False,
    "verified": False,
    "browser": False,
}


def _board(tmp_path):
    path = tmp_path / "board.md"
    path.write_text(BOARD, encoding="utf-8")
    return path


def _marks(path):
    return [line[3] for line in path.read_text(encoding="utf-8").splitlines()[1:]]


def _browser_board(path, label):
    path.write_text(
        "### X1\n"
        "- [ ] Production built it\n"
        "- [x] QC verified it\n"
        "- [ ] Pusher pushed it\n"
        "- [ ] Verifier verified Git and applicable live site\n"
        f"- [ ] {label}\n",
        encoding="utf-8",
    )
    return path


def test_browser_label_uses_environment_or_default(monkeypatch):
    monkeypatch.delenv("AIA_BROWSER_LABEL", raising=False)
    assert item_board.browser_label() == item_board.DEFAULT_BROWSER_LABEL
    monkeypatch.setenv("AIA_BROWSER_LABEL", "Pages reviewed")
    assert item_board.browser_label() == "Pages reviewed"
    monkeypatch.setenv("AIA_BROWSER_LABEL", "")
    assert item_board.browser_label() == item_board.DEFAULT_BROWSER_LABEL


def test_browser_stage_and_box_use_same_default_label(tmp_path, monkeypatch):
    monkeypatch.delenv("AIA_BROWSER_LABEL", raising=False)
    label = item_board.DEFAULT_BROWSER_LABEL
    first = _browser_board(tmp_path / "first.md", label)
    second = _browser_board(tmp_path / "second.md", label)
    assert item_board.update_item_board(first, "X1", STANDARD_STAGES) is True
    assert item_board.set_browser_box(second, "X1", True) is True
    assert label in first.read_text(encoding="utf-8")
    assert label in second.read_text(encoding="utf-8")


def test_browser_stage_and_box_use_environment_label(tmp_path, monkeypatch):
    monkeypatch.setenv("AIA_BROWSER_LABEL", "Pages reviewed")
    first = _browser_board(tmp_path / "first.md", "Pages reviewed")
    second = _browser_board(tmp_path / "second.md", "Pages reviewed")
    assert item_board.update_item_board(first, "X1", STANDARD_STAGES) is True
    assert item_board.set_browser_box(second, "X1", True) is True
    assert "Pages reviewed" in first.read_text(encoding="utf-8")
    assert "Pages reviewed" in second.read_text(encoding="utf-8")


def test_custom_label_ticks_only_that_row(tmp_path):
    path = _board(tmp_path)
    assert item_board.update_item_board(path, "X1", {"b": True}, labels=BROWSER) is True
    assert _marks(path) == [" ", " ", " ", " ", "x"]


def test_custom_label_untick(tmp_path):
    path = _board(tmp_path)
    assert item_board.update_item_board(path, "X1", {"b": True}, labels=BROWSER) is True
    assert item_board.update_item_board(path, "X1", {"b": False}, labels=BROWSER) is True
    assert _marks(path) == [" ", " ", " ", " ", " "]


def test_same_value_returns_false(tmp_path):
    path = _board(tmp_path)
    assert item_board.update_item_board(path, "X1", {"b": True}, labels=BROWSER) is True
    assert item_board.update_item_board(path, "X1", {"b": True}, labels=BROWSER) is False


def test_missing_row_raises_valueerror(tmp_path):
    path = _board(tmp_path)
    with pytest.raises(ValueError):
        item_board.update_item_board(path, "X1", {"b": True}, labels={"b": "No such row"})


def test_keys_must_match_labels(tmp_path):
    path = _board(tmp_path)
    with pytest.raises(ValueError):
        item_board.update_item_board(path, "X1", {"x": True}, labels=BROWSER)


def test_non_bool_raises(tmp_path):
    path = _board(tmp_path)
    with pytest.raises(ValueError):
        item_board.update_item_board(path, "X1", {"b": 1}, labels=BROWSER)


def test_default_behaviour_unchanged(tmp_path):
    path = _board(tmp_path)
    stages = {"worked": True, "qc": False, "pushed": False, "verified": False}
    assert item_board.update_item_board(path, "X1", stages) is True
    assert _marks(path) == ["x", " ", " ", " ", " "]
    bad = {"worked": False, "qc": True, "pushed": False, "verified": False}
    with pytest.raises(ValueError):
        item_board.update_item_board(path, "X1", bad)
