"""Tests for tools/meter_window.py."""
import importlib.util
import os

_PATH = os.path.join(os.path.dirname(__file__), '../tools/meter_window.py')
_spec = importlib.util.spec_from_file_location('meter_window_under_test', _PATH)
meter_window = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(meter_window)


def test_quarter_used():
    assert meter_window.used_percent(25, 100) == 25.0


def test_over_limit_is_capped():
    assert meter_window.used_percent(150, 100) == 100.0


def test_zero_limit_gives_zero():
    assert meter_window.used_percent(1, 0) == 0.0


def test_non_number_gives_zero():
    assert meter_window.used_percent('a', 5) == 0.0


def test_rounds_to_one_decimal():
    assert meter_window.used_percent(1, 3) == 33.3


def test_level_crit():
    assert meter_window.meter_level(95, 80, 90) == 'crit'


def test_level_warn():
    assert meter_window.meter_level(85, 80, 90) == 'warn'


def test_level_ok():
    assert meter_window.meter_level(10, 80, 90) == 'ok'


def test_level_non_number_is_ok():
    assert meter_window.meter_level('x', 80, 90) == 'ok'


def test_text_warn():
    assert meter_window.meter_text(85, 100, 80, 90) == '85.0% warn'


def test_text_zero_limit_is_ok():
    assert meter_window.meter_text(1, 0, 80, 90) == '0.0% ok'


def test_nonfinite_counters_and_thresholds_are_not_maxed():
    assert meter_window.used_percent(float("inf"), 20) == 0.0
    assert meter_window.used_percent(19, float("inf")) == 0.0
    assert meter_window.used_percent(10**400, 10**401) == 10.0
    assert meter_window.meter_level(float("inf"), 80, 95) == "ok"
