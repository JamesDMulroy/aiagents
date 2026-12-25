"""Tests for tools/slot_supply.py."""
from __future__ import annotations

import importlib.util
import os

_PATH = os.path.join(os.path.dirname(__file__), '../tools/slot_supply.py')
_spec = importlib.util.spec_from_file_location('slot_supply_under_test', _PATH)
slot_supply = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(slot_supply)


def test_free_slots():
    assert slot_supply.slots_free(4, 1) == 3


def test_reserved_slots_are_subtracted():
    assert slot_supply.slots_free(4, 1, 2) == 1


def test_never_negative():
    assert slot_supply.slots_free(2, 5) == 0


def test_string_counts_as_zero():
    assert slot_supply.slots_free('4', 1) == 0


def test_bool_counts_as_zero():
    assert slot_supply.slots_free(True, 0) == 0


def test_chains_to_cut_fills_free_slots():
    assert slot_supply.chains_to_cut(4, 1, 2) == 3


def test_chains_to_cut_uses_plan_min():
    assert slot_supply.chains_to_cut(0, 0, 2) == 2


def test_chains_to_cut_never_negative():
    assert slot_supply.chains_to_cut(1, 5, 2) == 0


def test_chains_to_cut_bad_types_count_as_zero():
    assert slot_supply.chains_to_cut('4', 1, 2) == 1
    assert slot_supply.chains_to_cut(4, None, True) == 4


def test_fill_report_full():
    report = slot_supply.fill_report(4, 4, 10, 2, 5)
    assert report['status'] == 'full'
    assert report['cut'] == 0


def test_fill_report_starved():
    report = slot_supply.fill_report(4, 2, 0, 0, 5)
    assert report['free'] == 2
    assert report['status'] == 'starved'


def test_fill_report_filling():
    report = slot_supply.fill_report(4, 2, 3, 2, 5)
    assert report['status'] == 'filling'
    assert report['cut'] == 0


def test_fill_report_fill_max_caps_cut():
    assert slot_supply.fill_report(4, 0, 0, 2, 1)['cut'] == 1


def test_fill_report_negative_fill_max_cuts_nothing():
    assert slot_supply.fill_report(4, 0, 0, 2, -3)['cut'] == 0



def test_negative_counts_use_the_invalid_value_default():
    from tools.slot_supply import slots_free
    assert slots_free(7, -2, 0) == 7
    assert slots_free(7, 4, -1) == 3
