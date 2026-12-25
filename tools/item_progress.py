"""Count piece states per item for the item progress line."""
from __future__ import annotations


def count_states(pieces):
    """Return {item: {state: count}} for a list of {'item', 'state'} dicts."""
    counts = {}
    if not isinstance(pieces, list):
        return counts
    for piece in pieces:
        if not isinstance(piece, dict):
            continue
        item = piece.get('item')
        state = piece.get('state')
        if not item or not state:
            continue
        states = counts.setdefault(item, {})
        states[state] = states.get(state, 0) + 1
    return counts


def _progress_counts(counts):
    if not isinstance(counts, dict):
        return 0, 0
    valid = {state: n for state, n in counts.items() if type(n) is int and n >= 0}
    return valid.get('verified', 0), sum(valid.values())


def percent_done(counts):
    """Return the integer percent of pieces in state 'verified'."""
    verified, total = _progress_counts(counts)
    return verified * 100 // total if total else 0


def progress_line(item, counts):
    """Return 'ITEM: D of T pieces (P%)', or 'ITEM: no pieces' for none."""
    verified, total = _progress_counts(counts)
    if total == 0:
        return '%s: no pieces' % item
    return '%s: %d of %d pieces (%d%%)' % (item, verified, total, verified * 100 // total)
