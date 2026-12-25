"""Count free worker slots from plain numbers."""
from __future__ import annotations


def _count(value):
    return value if type(value) is int and value >= 0 else 0


def slots_free(total, running, reserved=0):
    return max(0, _count(total) - _count(running) - _count(reserved))


def chains_to_cut(free, plan_len, plan_min):
    return max(0, max(_count(plan_min), _count(free)) - _count(plan_len))


def fill_report(total, running, plan_len, plan_min, fill_max):
    free = slots_free(total, running)
    cut = min(chains_to_cut(free, plan_len, plan_min), max(0, _count(fill_max)))
    if free == 0:
        status = 'full'
    elif _count(plan_len) == 0:
        status = 'starved'
    else:
        status = 'filling'
    return {'free': free, 'cut': cut, 'status': status}
