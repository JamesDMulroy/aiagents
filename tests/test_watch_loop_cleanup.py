"""Static checks for the watch loop's optional cleanup integration."""

import re
from pathlib import Path


WATCH_LOOP = Path(__file__).parents[1] / "bin" / "watch-loop.ps1"


def watch_loop_text():
    """Read the watch loop source.

    Parameters: none.
    Returns: the watch loop source as text.
    Raises: OSError if the source cannot be read.
    """
    return WATCH_LOOP.read_text(encoding="utf-8")


def test_cleanup_parameters_are_optional_strings():
    """Require optional string parameters for cleanup paths.

    Parameters: none.
    Returns: none.
    Raises: AssertionError when a required declaration is missing.
    """
    text = watch_loop_text()
    names = ("CleanupScript", "CleanupSettings", "CleanupLedger", "CleanupCheckpoint", "CleanupReport")
    assert all(
        re.search(rf"\[string\]\${name}\s*=\s*''", text) for name in names
    )


def test_cleanup_requires_script_and_settings():
    """Require cleanup invocation to be guarded by both required paths.

    Parameters: none.
    Returns: none.
    Raises: AssertionError when the required guard is absent.
    """
    text = watch_loop_text()
    assert re.search(
        r"if\s*\(\s*\$CleanupScript\s*-and\s*\$CleanupSettings\s*\)\s*\{(?s:.*?)cleanup",
        text,
    )


def test_cleanup_passes_all_paths_in_try_catch():
    """Require the cleanup command and all four path arguments in try/catch.

    Parameters: none.
    Returns: none.
    Raises: AssertionError when invocation wiring is incomplete.
    """
    text = watch_loop_text()
    assert re.search(
        r"try\s*\{(?s:.*?\$CleanupScript.*?--settings(?s:.*?)\$CleanupSettings"
        r"(?s:.*?)--ledger(?s:.*?)\$CleanupLedger(?s:.*?)--checkpoint(?s:.*?)"
        r"\$CleanupCheckpoint(?s:.*?)--report(?s:.*?)\$CleanupReport)(?s:.*?)\}\s*catch",
        text,
    )


def test_cleanup_output_is_one_prefixed_log_line():
    """Require cleanup output to be reduced to one line with its log prefix.

    Parameters: none.
    Returns: none.
    Raises: AssertionError when output reduction or the prefix is absent.
    """
    text = watch_loop_text()
    assert re.search(
        r"(?s)cleanup.*Select-Object\s+-Last\s+1.*cleanup:\s*\$",
        text,
    )


def test_cleanup_uses_the_existing_step_timeout():
    """Require cleanup waiting to use the loop's existing step timeout.

    Parameters: none.
    Returns: none.
    Raises: AssertionError when cleanup uses a different timeout or waits unbounded.
    """
    text = watch_loop_text()
    assert re.search(
        r"(?s)cleanup.*(?:Wait-(?:Job|Process).*?-Timeout\s+\$PauseSeconds|"
        r"-Timeout\s+\$PauseSeconds.*cleanup)",
        text,
    )
