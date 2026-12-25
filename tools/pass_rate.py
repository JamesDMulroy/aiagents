"""Pass rate helpers: turn result counts into a rate between 0.0 and 1.0."""
from __future__ import annotations

import math
from fractions import Fraction


def _is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def rate(passed, total):
    if not _is_number(passed) or not _is_number(total):
        return 0.0
    if any(isinstance(n, float) and not math.isfinite(n) for n in (passed, total)):
        return 0.0
    if total <= 0 or passed <= 0:
        return 0.0
    if passed >= total:
        return 1.0
    return round(float(Fraction(passed) / Fraction(total)), 3)


def by_group(rows):
    groups = {}
    if not isinstance(rows, list):
        return groups
    for row in rows:
        if not isinstance(row, dict):
            continue
        group = row.get('group')
        if not isinstance(group, str) or not group:
            continue
        entry = groups.setdefault(group, {'pass': 0, 'total': 0})
        entry['total'] += 1
        if row.get('result') == 'pass':
            entry['pass'] += 1
    for entry in groups.values():
        entry['rate'] = rate(entry['pass'], entry['total'])
    return groups


def worst_groups(stats, n):
    if not isinstance(n, int) or isinstance(n, bool) or n < 1:
        return []
    if not isinstance(stats, dict):
        return []
    ranked = []
    for name, entry in stats.items():
        if not isinstance(entry, dict) or not _is_number(entry.get('total')) or entry['total'] <= 0:
            continue
        ranked.append((entry.get('rate', 0.0), name))
    ranked.sort()
    return [name for _, name in ranked[:n]]
