from pathlib import Path


def test_ai_json_write_uses_atomic_mutex_swap():
    source = (Path(__file__).parents[1] / "src" / "agents.ps1").read_text(
        encoding="utf-8"
    )
    start = source.index("function _ai-json-write")
    end = source.find("\nfunction ", start + 1)
    function = source[start:] if end == -1 else source[start:end]

    assert "Global\\AIAgentsState" in function
    assert "$tmp = \"$Path.$PID.tmp\"" in function
    assert "[System.IO.File]::Move($tmp, $Path, $true)" in function
