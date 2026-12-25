"""Tests for the exit_code log helper."""
from __future__ import annotations

import importlib.util
import os

_PATH = os.path.join(os.path.dirname(__file__), '../tools/log_summary.py')
_spec = importlib.util.spec_from_file_location('log_summary_under_test', _PATH)
assert _spec is not None and _spec.loader is not None
log_summary = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(log_summary)


def test_exit_code_phrase():
    assert log_summary.exit_code('run\nexit code 2') == 2


def test_last_match_wins():
    assert log_summary.exit_code('exit code 1\nretry\nexit=0\ndone') == 0


def test_uppercase_equals_form():
    assert log_summary.exit_code('EXIT=0') == 0


def test_no_match_gives_none():
    assert log_summary.exit_code('all good') is None


def test_non_str_gives_none():
    assert log_summary.exit_code(None) is None


def test_timed_out_is_timeout():
    assert log_summary.is_timeout('timed out after 600s') is True


def test_ok_is_not_timeout():
    assert log_summary.is_timeout('ok') is False


def test_non_str_is_not_timeout():
    assert log_summary.is_timeout(None) is False


def test_classify_timeout():
    assert log_summary.classify_log('timed out after 600s') == 'timeout'


def test_classify_error():
    assert log_summary.classify_log('step 1\nTraceback (most recent call last)') == 'error'


def test_classify_ok():
    assert log_summary.classify_log('all good') == 'ok'


def test_classify_timeout_wins_over_error():
    assert log_summary.classify_log('error: boom\ntimed out') == 'timeout'


def test_summary_line_error():
    assert log_summary.summary_line('a', 'exit code 1 error') == 'a: error exit=1'


def test_summary_line_ok_unknown_exit():
    assert log_summary.summary_line('a', 'fine') == 'a: ok exit=?'


def test_zero_summaries_do_not_hide_actual_errors():
    assert log_summary.classify_log("0 errors; Zero failures reported") == "ok"
    assert log_summary.classify_log("Errors: -1; failures=0") == "ok"
    assert log_summary.classify_log("0 errors in step 1; step 2: 1 error") == "error"
