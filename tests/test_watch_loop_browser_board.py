"""Static checks for the watch loop's browser review board integration."""

import re
from pathlib import Path


WATCH_LOOP = Path(__file__).parents[1] / "bin" / "watch-loop.ps1"


def _watch_loop_text():
    """Read the watch-loop source.

    Parameters: none. Returns: the PowerShell source text. Raises: OSError or
    UnicodeError when the source cannot be read.
    """
    return WATCH_LOOP.read_text(encoding="utf-8")


def test_browser_board_parameters_are_declared():
    """Check browser-board parameters.

    Parameters: none. Returns: None. Raises: AssertionError on mismatch.
    """
    source = _watch_loop_text()
    assert re.search(
        r"\[string\]\$BrowserBoardScript\s*=\s*''\s*,?\s*"
        r"\[string\]\$BrowserBoardArgs\s*=\s*''",
        source,
    )


def test_browser_board_call_is_guarded_by_script_configuration():
    """Check the configured-script guard.

    Parameters: none. Returns: None. Raises: AssertionError on mismatch.
    """
    source = _watch_loop_text()
    assert re.search(
        r"if\s*\(\s*\$BrowserBoardScript\s*\)\s*\{.*?"
        r"&\s*pwsh\b.*?\$BrowserBoardScript.*?\$BrowserBoardArgs.*?\}",
        source,
        re.DOTALL,
    )


def test_browser_board_call_is_inside_try_catch():
    """Check exception handling around the call.

    Parameters: none. Returns: None. Raises: AssertionError on mismatch.
    """
    source = _watch_loop_text()
    assert re.search(
        r"if\s*\(\s*\$BrowserBoardScript\s*\)\s*\{\s*"
        r"try\s*\{.*?&\s*pwsh\b.*?\$BrowserBoardScript.*?"
        r"\}\s*catch\s*\{.*?\}",
        source,
        re.DOTALL,
    )


def test_browser_board_output_is_written_to_loop_log():
    """Check one-line output logging.

    Parameters: none. Returns: None. Raises: AssertionError on mismatch.
    """
    source = _watch_loop_text()
    assert re.search(
        r"if\s*\(\s*\$BrowserBoardScript\s*\)\s*\{.*?"
        r"\$browserBoard(?:Last|Output).*?Add-Content\s+-LiteralPath\s+"
        r"\$EventFile.*?\$browserBoard(?:Last|Output).*?\}",
        source,
        re.DOTALL | re.IGNORECASE,
    )
