import importlib.util
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def _next_slot_items(open_ids, busy_ids, slots):
    spec = importlib.util.spec_from_file_location("slot_fill", ROOT / "bin" / "slot-fill.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.next_slot_items(open_ids, busy_ids, slots)


def test_next_slot_items_filters_busy_ids_in_order():
    assert _next_slot_items(["a", "b", "c", "d"], ["b"], 2) == ["a", "c"]


def test_next_slot_items_drops_repeated_ids():
    assert _next_slot_items(["a", "a", "b"], [], 5) == ["a", "b"]


def test_next_slot_items_returns_empty_when_all_ids_are_busy():
    assert _next_slot_items(["a"], ["a"], 3) == []


def test_next_slot_items_returns_empty_for_non_positive_slots():
    assert _next_slot_items(["a", "b"], [], 0) == []


def test_next_slot_items_returns_empty_for_no_open_ids():
    assert _next_slot_items([], [], 2) == []


def test_next_slot_items_does_not_change_inputs():
    open_ids = ["a", "a", "b"]
    busy_ids = ["c"]
    original_open_ids = open_ids.copy()
    original_busy_ids = busy_ids.copy()

    _next_slot_items(open_ids, busy_ids, 2)

    assert open_ids == original_open_ids
    assert busy_ids == original_busy_ids
