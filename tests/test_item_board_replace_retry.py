import importlib.util
import os
from pathlib import Path

import pytest


SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "item-board.py"
spec = importlib.util.spec_from_file_location("item_board_under_test", SCRIPT)
item_board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(item_board)


BOARD = (
    "### X1\n"
    "- [ ] Production built it\n"
    "- [ ] QC verified it\n"
    "- [ ] Pusher pushed it\n"
    "- [ ] Verifier verified Git and applicable live site\n"
    "- [ ] Browser reviewer checked pages and wording\n"
)


def _board(tmp_path):
    path = tmp_path / "board.md"
    path.write_text(BOARD, encoding="utf-8")
    return path


def _update(path):
    return item_board.update_item_board(
        path,
        "X1",
        {"worked": True, "qc": False, "pushed": False, "verified": False, "browser": False},
        {
            "worked": "Production built it",
            "qc": "QC verified it",
            "pushed": "Pusher pushed it",
            "verified": "Verifier verified Git and applicable live site",
            "browser": "Browser reviewer checked pages and wording",
        },
    )


def test_replace_retries_permission_error_then_succeeds(tmp_path, monkeypatch):
    path = _board(tmp_path)
    real_replace = item_board.os.replace
    calls = []

    def fake_replace(source, target):
        calls.append((source, target))
        if len(calls) < 3:
            raise PermissionError("busy")
        return real_replace(source, target)

    monkeypatch.setattr(item_board.os, "replace", fake_replace)
    monkeypatch.setattr(item_board.time, "sleep", lambda seconds: None)

    assert _update(path) is True
    assert path.read_text(encoding="utf-8").startswith("### X1\n- [x] Production built it\n")
    assert len(calls) == 3


def test_replace_reraises_after_five_permission_errors(tmp_path, monkeypatch):
    path = _board(tmp_path)
    calls = []

    def fake_replace(source, target):
        calls.append((source, target))
        raise PermissionError("busy")

    monkeypatch.setattr(item_board.os, "replace", fake_replace)
    monkeypatch.setattr(item_board.time, "sleep", lambda seconds: None)

    with pytest.raises(PermissionError):
        _update(path)
    assert len(calls) == 5


def test_replace_reraises_file_not_found_immediately(tmp_path, monkeypatch):
    path = _board(tmp_path)
    calls = []

    def fake_replace(source, target):
        calls.append((source, target))
        raise FileNotFoundError("missing")

    monkeypatch.setattr(item_board.os, "replace", fake_replace)
    monkeypatch.setattr(item_board.time, "sleep", lambda seconds: None)

    with pytest.raises(FileNotFoundError):
        _update(path)
    assert len(calls) == 1
