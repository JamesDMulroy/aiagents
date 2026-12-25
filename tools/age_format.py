"""Split a number of seconds into whole days, hours and minutes."""
from __future__ import annotations

import math


def _valid(value):
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and value >= 0 and (not isinstance(value, float) or math.isfinite(value)))


def age_parts(seconds):
    if not _valid(seconds):
        return (0, 0, 0)
    total = int(seconds)
    days, rest = divmod(total, 86400)
    hours, rest = divmod(rest, 3600)
    return (days, hours, rest // 60)


def age_text(seconds):
    days, hours, minutes = age_parts(seconds)
    if days:
        return f'{days}d'
    if hours:
        return f'{hours}h'
    if minutes:
        return f'{minutes}m'
    return '<1m'


def is_stale(age_s, limit_s):
    return _valid(age_s) and _valid(limit_s) and age_s > limit_s
