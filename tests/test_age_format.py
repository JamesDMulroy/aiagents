"""Tests for tools/age_format.py."""
from __future__ import annotations

import importlib.util
import os

_PATH = os.path.join(os.path.dirname(__file__), '../tools/age_format.py')
_spec = importlib.util.spec_from_file_location('age_format_under_test', _PATH)
assert _spec is not None and _spec.loader is not None
age_format = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(age_format)


def test_days_hours_minutes():
    assert age_format.age_parts(90061) == (1, 1, 1)


def test_under_a_minute():
    assert age_format.age_parts(59) == (0, 0, 0)


def test_negative():
    assert age_format.age_parts(-5) == (0, 0, 0)


def test_none():
    assert age_format.age_parts(None) == (0, 0, 0)


def test_text_days():
    assert age_format.age_text(172800) == '2d'


def test_text_hours():
    assert age_format.age_text(7200) == '2h'


def test_text_minutes():
    assert age_format.age_text(300) == '5m'


def test_text_under_a_minute():
    assert age_format.age_text(10) == '<1m'


def test_stale_over_limit():
    assert age_format.is_stale(10, 5) is True


def test_stale_at_limit():
    assert age_format.is_stale(5, 5) is False


def test_stale_not_a_number():
    assert age_format.is_stale('a', 5) is False


def test_stale_refuses_bad_numbers_without_overflow():
    for bad in (float("nan"), float("inf"), float("-inf"), -0.1, -1, True):
        assert not age_format.is_stale(bad, 5)
        assert not age_format.is_stale(5, bad)
    assert age_format.is_stale(10**500, 10**499)
