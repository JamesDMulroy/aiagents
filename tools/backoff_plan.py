"""Pure retry-delay arithmetic; this module never starts or sleeps a retry."""

def delay_for(attempt: int, base: int, cap: int) -> int:
    """Return min(cap, base * 2**attempt), with zero-based attempts.

    All inputs are nonnegative whole numbers (booleans are not accepted).
    Base and cap are in seconds. Compare bit lengths before shifting so
    even enormous attempt counts never allocate a larger value than the cap.
    """
    for name, value in (('attempt', attempt), ('base', base), ('cap', cap)):
        if type(value) is not int:
            raise TypeError(f'{name} must be an integer')
        if value < 0:
            raise ValueError(f'{name} must be nonnegative')
    if not base or not cap:
        return 0
    if base >= cap or attempt >= (cap // base).bit_length():
        return cap
    return min(cap, base << attempt)
