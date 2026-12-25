"""Tests for tools/item_progress.py."""
import importlib.util
import os

_PATH = os.path.join(os.path.dirname(__file__), '..', 'tools', 'item_progress.py')
_spec = importlib.util.spec_from_file_location('item_progress_under_test', _PATH)
item_progress = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(item_progress)


def test_counts_three_pieces_over_two_items():
    pieces = [
        {'item': 'a', 'state': 'done'},
        {'item': 'a', 'state': 'open'},
        {'item': 'b', 'state': 'done'},
    ]
    assert item_progress.count_states(pieces) == {
        'a': {'done': 1, 'open': 1},
        'b': {'done': 1},
    }


def test_piece_without_state_is_skipped():
    pieces = [{'item': 'a'}, {'item': 'a', 'state': 'done'}]
    assert item_progress.count_states(pieces) == {'a': {'done': 1}}


def test_non_dict_entry_is_skipped():
    pieces = ['junk', {'item': 'a', 'state': 'done'}]
    assert item_progress.count_states(pieces) == {'a': {'done': 1}}


def test_none_gives_empty():
    assert item_progress.count_states(None) == {}


def test_percent_one_of_four():
    assert item_progress.percent_done({'verified': 1, 'queued': 3}) == 25


def test_percent_rounds_down():
    assert item_progress.percent_done({'verified': 2, 'queued': 1}) == 66


def test_percent_empty_is_zero():
    assert item_progress.percent_done({}) == 0


def test_percent_bad_count_is_zero():
    assert item_progress.percent_done({'verified': 'x'}) == 0


def test_percent_all_verified():
    assert item_progress.percent_done({'verified': 4}) == 100


def test_line_one_of_four():
    line = item_progress.progress_line('X1', {'verified': 1, 'queued': 3})
    assert line == 'X1: 1 of 4 pieces (25%)'


def test_line_no_pieces():
    assert item_progress.progress_line('X1', {}) == 'X1: no pieces'


def test_line_all_verified():
    assert item_progress.progress_line('X1', {'verified': 4}).endswith('(100%)')



def test_invalid_verified_count_is_excluded_in_all_fields():
    from tools.item_progress import progress_line
    for invalid in ('bad', True, -1, 1.5):
        assert progress_line('A', {'verified': invalid, 'pending': 1}) == 'A: 0 of 1 pieces (0%)'
