from pathlib import Path


INSTALL_PS1 = Path(__file__).resolve().parents[1] / "install.ps1"


def test_ai_detect_encoding_handles_boms_and_bom_free_utf8():
    source = INSTALL_PS1.read_text(encoding="utf-8")

    assert "function _ai-detect-encoding" in source
    assert "0xEF" in source
    assert "0xBB" in source
    assert "0xBF" in source
    assert "0xFF" in source
    assert "0xFE" in source
    assert "[Text.UTF8Encoding]::new($false)" in source

