"""Summarise a log in one short line so a cheap worker can triage failures."""
from __future__ import annotations

import re

_EXIT = re.compile(r'exit code (\d+)|exit=(\d+)', re.IGNORECASE)


def exit_code(text):
    if not isinstance(text, str):
        return None
    code = None
    for line in text.splitlines():
        found = _EXIT.findall(line)
        if found:
            code = int(found[-1][0] or found[-1][1])
    return code


def is_timeout(text):
    if not isinstance(text, str):
        return False
    lowered = text.lower()
    return any(m in lowered for m in ('timed out', 'timeout', 'step cap'))


def _has_error(text):
    if not isinstance(text, str):
        return False
    cleaned = re.sub(
        r'(?<![\w.-])(?:zero|no|0+|-[0-9]+)[ \t]+(?:errors?|failures?|exceptions?)\b'
        r'|\b(?:errors?|failures?|exceptions?)[ \t]*[:=][ \t]*(?:zero|0+|-[0-9]+)\b',
        '', text, flags=re.IGNORECASE,
    )
    return bool(re.search(r'\b(?:errors?|traceback|failed|failures?|exceptions?)\b',
                          cleaned, re.IGNORECASE))


def classify_log(text):
    if is_timeout(text):
        return 'timeout'
    if _has_error(text):
        return 'error'
    return 'ok'


def summary_line(name, text):
    code = exit_code(text)
    return f"{name}: {classify_log(text)} exit={'?' if code is None else code}"
