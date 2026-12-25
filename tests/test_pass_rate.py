"""Tests for tools/pass_rate.py."""
import importlib.util
import os

_PATH = os.path.join(os.path.dirname(__file__), '../tools/pass_rate.py')
_spec = importlib.util.spec_from_file_location('pass_rate_under_test', _PATH)
pass_rate = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pass_rate)


def test_fraction_is_rounded_to_three_decimals():
    assert pass_rate.rate(1, 3) == 0.333


def test_all_passed_is_one():
    assert pass_rate.rate(3, 3) == 1.0


def test_zero_total_is_zero():
    assert pass_rate.rate(1, 0) == 0.0


def test_result_is_capped_at_one():
    assert pass_rate.rate(5, 4) == 1.0


def test_non_number_is_zero():
    assert pass_rate.rate('a', 3) == 0.0


def test_group_counts_passes_and_total():
    rows = [
        {'group': 'a', 'result': 'pass'},
        {'group': 'a', 'result': 'pass'},
        {'group': 'a', 'result': 'fail'},
    ]
    assert pass_rate.by_group(rows) == {'a': {'pass': 2, 'total': 3, 'rate': 0.667}}


def test_two_groups_give_two_keys():
    rows = [{'group': 'a', 'result': 'pass'}, {'group': 'b', 'result': 'fail'}]
    assert set(pass_rate.by_group(rows)) == {'a', 'b'}


def test_bad_row_is_skipped():
    rows = ['x', {'result': 'pass'}, {'group': '', 'result': 'pass'}, {'group': 'a', 'result': 'pass'}]
    assert pass_rate.by_group(rows) == {'a': {'pass': 1, 'total': 1, 'rate': 1.0}}


def test_none_gives_empty_dict():
    assert pass_rate.by_group(None) == {}


_STATS = {
    'b': {'pass': 1, 'total': 2, 'rate': 0.5},
    'a': {'pass': 1, 'total': 2, 'rate': 0.5},
    'c': {'pass': 0, 'total': 2, 'rate': 0.0},
    'd': {'pass': 2, 'total': 2, 'rate': 1.0},
    'e': {'pass': 0, 'total': 0, 'rate': 0.0},
}


def test_worst_lowest_rate_comes_first():
    assert pass_rate.worst_groups(_STATS, 10)[0] == 'c'


def test_worst_ties_are_sorted_by_name():
    assert pass_rate.worst_groups(_STATS, 10) == ['c', 'a', 'b', 'd']


def test_worst_total_zero_is_skipped():
    assert 'e' not in pass_rate.worst_groups(_STATS, 10)


def test_worst_n_one_returns_one_name():
    assert pass_rate.worst_groups(_STATS, 1) == ['c']


def test_worst_n_zero_gives_empty_list():
    assert pass_rate.worst_groups(_STATS, 0) == []



def test_large_integer_ratios_stay_finite():
    from tools.pass_rate import rate
    assert rate(10**400, 10**401) == 0.1
    assert rate(10**401, 100.0) == 1.0
    assert rate(float('inf'), 10**400) == 0.0
