"""Tests for tools/setting_diff.py."""
from __future__ import annotations

import importlib.util
import os

_PATH = os.path.join(os.path.dirname(__file__), '../tools/setting_diff.py')
_spec = importlib.util.spec_from_file_location('setting_diff_under_test', _PATH)
setting_diff = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(setting_diff)


def test_changed_value_is_listed():
    assert setting_diff.changed_keys({'a': 1, 'b': 2}, {'a': 1, 'b': 3}) == ['b']


def test_keys_in_only_one_side_are_not_listed():
    assert setting_diff.changed_keys({'a': 1, 'x': 1}, {'a': 1, 'y': 2}) == []


def test_equal_dicts_give_empty_list():
    assert setting_diff.changed_keys({'a': 1, 'b': 2}, {'a': 1, 'b': 2}) == []


def test_none_gives_empty_list():
    assert setting_diff.changed_keys(None, {'a': 1}) == []
    assert setting_diff.changed_keys({'a': 1}, None) == []


def test_added_key_is_listed():
    assert setting_diff.added_removed({'a': 1}, {'a': 1, 'b': 2}) == (['b'], [])


def test_removed_key_is_listed():
    assert setting_diff.added_removed({'a': 1}, {}) == ([], ['a'])


def test_added_removed_none_counts_as_empty():
    assert setting_diff.added_removed(None, {'x': 1}) == (['x'], [])


def test_diff_settings_mixed_example_returns_all_three_parts():
    old = {'keep': 1, 'gone': 2, 'moved': 3}
    new = {'keep': 1, 'fresh': 4, 'moved': 5}
    assert setting_diff.diff_settings(old, new) == {
        'added': ['fresh'],
        'removed': ['gone'],
        'changed': ['moved'],
    }


def test_diff_settings_no_difference_gives_three_empty_parts():
    assert setting_diff.diff_settings({'a': 1}, {'a': 1}) == {
        'added': [],
        'removed': [],
        'changed': [],
    }


def test_diff_settings_exposes_only_keys():
    result = setting_diff.diff_settings({'a': 'old-marker'}, {'a': 'new-marker'})
    assert result['changed'] == ['a']
    assert 'marker' not in repr(result)
    assert 'marker' not in repr(setting_diff.render_diff(result))


def test_render_diff_added_key_gives_plus_line():
    assert setting_diff.render_diff({'added': ['b'], 'removed': [], 'changed': []}) == ['+ b']


def test_render_diff_changed_gives_tilde_line():
    diff = {'added': [], 'removed': [], 'changed': ['a']}
    assert setting_diff.render_diff(diff) == ['~ a']


def test_render_diff_order_is_added_removed_changed():
    diff = {'added': ['z', 'y'], 'removed': ['x'], 'changed': ['b', 'a']}
    assert setting_diff.render_diff(diff) == [
        '+ y',
        '+ z',
        '- x',
        '~ a',
        '~ b',
    ]


def test_render_diff_empty_diff_gives_empty_list():
    assert setting_diff.render_diff({'added': [], 'removed': [], 'changed': []}) == []
