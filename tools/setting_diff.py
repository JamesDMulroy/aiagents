"""Compare two settings dicts and report which keys changed."""
from __future__ import annotations


def changed_keys(old, new):
    """Return the sorted keys present in both dicts whose values differ."""
    if not isinstance(old, dict) or not isinstance(new, dict):
        return []
    return sorted(key for key in old.keys() & new.keys() if old[key] != new[key])


def added_removed(old, new):
    """Return (added, removed) sorted key lists; non-dict input counts as empty."""
    old = old if isinstance(old, dict) else {}
    new = new if isinstance(new, dict) else {}
    return sorted(new.keys() - old.keys()), sorted(old.keys() - new.keys())


def diff_settings(old, new):
    """Return sorted key lists for additions, removals and value changes."""
    added, removed = added_removed(old, new)
    changed = changed_keys(old, new)
    return {'added': added, 'removed': removed, 'changed': changed}


def render_diff(diff):
    """Return display lines containing only a change symbol and key name."""
    diff = diff if isinstance(diff, dict) else {}
    lines = ['+ %s' % key for key in sorted(diff.get('added', []))]
    lines += ['- %s' % key for key in sorted(diff.get('removed', []))]
    lines += ['~ %s' % key for key in sorted(diff.get('changed', []))]
    return lines
