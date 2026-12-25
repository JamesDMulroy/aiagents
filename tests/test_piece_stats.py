import pytest

from tools.piece_stats import consecutive_failures, needs_step_up


@pytest.mark.parametrize(
    ("rows", "model", "expected"),
    [
        ([{"model": "kimi", "result": "pass"},
          {"model": "kimi", "result": "fail"},
          {"model": "kimi", "result": "fail"}], "kimi", 2),
        ([{"model": "kimi", "result": "fail"},
          {"model": "kimi", "result": "fail"},
          {"model": "kimi", "result": "pass"}], "kimi", 0),
        ([{"model": "kimi", "result": "fail"},
          {"model": "kimi", "result": "refused"},
          {"model": "kimi", "result": "fail"}], "kimi", 2),
        ([{"model": "other", "result": "fail"},
          {"model": "kimi", "result": "error"},
          {"model": "other", "result": "stopped"},
          {"model": "kimi", "result": "check-timeout"}], "kimi", 2),
        ([{"model": "kimi", "result": "fail"},
          {"model": "kimi", "result": "done"},
          {"model": "kimi", "result": "no-change"}], "kimi", 0),
        ([], "kimi", 0),
    ],
)
def test_consecutive_failures(rows: list[dict[str, str]], model: str, expected: int) -> None:
    assert consecutive_failures(rows, model) == expected


def test_needs_step_up_uses_default_limit_of_two() -> None:
    rows = [
        {"model": "kimi", "result": "fail"},
        {"model": "kimi", "result": "error"},
    ]

    assert needs_step_up(rows, "kimi") is True
    assert needs_step_up(rows[:1], "kimi") is False


def test_needs_step_up_honors_explicit_limit() -> None:
    rows = [
        {"model": "kimi", "result": "fail"},
        {"model": "kimi", "result": "stopped"},
    ]

    assert needs_step_up(rows, "kimi", limit=3) is False
