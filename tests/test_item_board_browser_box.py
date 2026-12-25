import importlib.util
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "bin" / "item-board.py"
STANDARD = [
    "Production built it",
    "QC verified it",
    "Pusher pushed it",
    "Verifier verified Git and applicable live site",
]


def load_module():
    spec = importlib.util.spec_from_file_location("item_board_under_test", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def section(item_id, browser_label="Browser reviewer checked pages and wording"):
    rows = list(STANDARD)
    if browser_label is not None:
        rows.append(browser_label)
    return f"### {item_id}\n" + "".join(f"- [ ] {row}\n" for row in rows)


def make_board(tmp_path, browser_label="Browser reviewer checked pages and wording"):
    path = tmp_path / "board.md"
    path.write_text(
        section("X1", browser_label) + "\n" + section("X2", browser_label),
        encoding="utf-8",
    )
    return path


def ticked_rows(path, item_id):
    lines = path.read_text(encoding="utf-8").splitlines()
    start = lines.index(f"### {item_id}") + 1
    rows = []
    for line in lines[start:]:
        if line.startswith("### "):
            break
        if line.startswith("- [x] "):
            rows.append(line[6:])
    return rows


def test_default_label_ticks_box(tmp_path, monkeypatch):
    monkeypatch.delenv("AIA_BROWSER_LABEL", raising=False)
    module = load_module()
    path = make_board(tmp_path)
    assert module.set_browser_box(path, "X1", True) is True
    assert ticked_rows(path, "X1") == ["Browser reviewer checked pages and wording"]
    assert ticked_rows(path, "X2") == []


def test_env_label_used(tmp_path, monkeypatch):
    monkeypatch.setenv("AIA_BROWSER_LABEL", "Outside review passed it")
    module = load_module()
    path = make_board(tmp_path, "Outside review passed it")
    assert module.set_browser_box(path, "X1", True) is True
    assert ticked_rows(path, "X1") == ["Outside review passed it"]
    assert ticked_rows(path, "X2") == []


def test_label_argument_beats_env(tmp_path, monkeypatch):
    monkeypatch.setenv("AIA_BROWSER_LABEL", "Outside review passed it")
    module = load_module()
    path = make_board(tmp_path, "Custom review passed it")
    assert module.set_browser_box(path, "X1", True, label="Custom review passed it") is True
    assert ticked_rows(path, "X1") == ["Custom review passed it"]
    assert ticked_rows(path, "X2") == []


def test_untick_returns_true_then_false(tmp_path, monkeypatch):
    monkeypatch.delenv("AIA_BROWSER_LABEL", raising=False)
    module = load_module()
    path = make_board(tmp_path)
    assert module.set_browser_box(path, "X1", True) is True
    assert module.set_browser_box(path, "X1", False) is True
    assert module.set_browser_box(path, "X1", False) is False
    assert ticked_rows(path, "X1") == []


def test_non_bool_raises_valueerror(tmp_path, monkeypatch):
    monkeypatch.delenv("AIA_BROWSER_LABEL", raising=False)
    module = load_module()
    path = make_board(tmp_path)
    before = path.read_text(encoding="utf-8")
    with pytest.raises(ValueError):
        module.set_browser_box(path, "X1", "yes")
    assert path.read_text(encoding="utf-8") == before


def test_missing_row_raises_valueerror(tmp_path, monkeypatch):
    monkeypatch.delenv("AIA_BROWSER_LABEL", raising=False)
    module = load_module()
    path = make_board(tmp_path, None)
    with pytest.raises(ValueError):
        module.set_browser_box(path, "X1", True)
