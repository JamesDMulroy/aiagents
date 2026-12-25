from pathlib import Path


def _source():
    path = Path(__file__).resolve().parents[1] / "bin" / "claude_usage_hook.py"
    return path.read_text(encoding="utf-8")


def test_source_has_no_private_marker():
    private_marker = ".claude-" + "bin" + "ho"
    assert private_marker not in _source().lower()


def test_no_second_account_label():
    # The hook writes one agent label only.
    source = _source()
    assert "claudeAltConfigMarker" not in source
    assert 'agent = "cc"' in source


def test_cc_label_remains():
    source = _source()
    assert '"cc"' in source
