import pytest

from tools.backoff_plan import delay_for


@pytest.mark.parametrize(
    ('attempt', 'base', 'cap', 'expected'),
    [
        (0, 2, 10, 2),
        (1, 2, 10, 4),
        (2, 2, 10, 8),
        (3, 2, 10, 10),
        (10**100, 2, 10, 10),
        (0, 5, 1, 1),
        (4, 1, 16, 16),
        (3, 1, 16, 8),
        (10**100, 0, 40, 0),
        (10**100, 3, 0, 0),
    ],
)
def test_delay_for(attempt, base, cap, expected):
    assert delay_for(attempt, base, cap) == expected


@pytest.mark.parametrize(
    ('args', 'kind'),
    [
        ((-1, 2, 10), ValueError),
        ((0, -1, 10), ValueError),
        ((0, 1, -10), ValueError),
        ((0.5, 2, 10), TypeError),
        ((True, 2, 10), TypeError),
        ((0, True, 10), TypeError),
        ((0, 2, '10'), TypeError),
    ],
)
def test_delay_for_rejects_invalid_input(args, kind):
    with pytest.raises(kind):
        delay_for(*args)
