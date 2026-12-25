"""Show the used share of a usage window as a percent."""
from __future__ import annotations

from fractions import Fraction
import math


def _is_number(value):
    return (isinstance(value, (int, float)) and not isinstance(value, bool)
            and (not isinstance(value, float) or math.isfinite(value)))


def used_percent(used, limit):
    """Return used/limit as a percent rounded to 0.1 and limited to 0.0..100.0; 0.0 for bad input."""
    if not _is_number(used) or not _is_number(limit) or limit <= 0:
        return 0.0
    if used <= 0:
        return 0.0
    if used >= limit:
        return 100.0
    percent = 100 * Fraction(used) / Fraction(limit)
    return round(float(percent), 1)


def meter_level(pct, warn, crit):
    """Return 'crit' when pct >= crit, 'warn' when pct >= warn, else 'ok'; 'ok' for non-numbers."""
    if not _is_number(pct) or not _is_number(warn) or not _is_number(crit):
        return 'ok'
    if pct >= crit:
        return 'crit'
    if pct >= warn:
        return 'warn'
    return 'ok'


def meter_text(used, limit, warn, crit):
    """Return 'PCT% LEVEL' such as '85.0% warn'."""
    pct = used_percent(used, limit)
    return f'{pct}% {meter_level(pct, warn, crit)}'
