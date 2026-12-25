import pathlib

DOC = pathlib.Path(__file__).resolve().parent.parent / "docs" / "AI-ROUTING.md"


def _section():
    lines = DOC.read_text(encoding="utf-8").splitlines()
    return "\n".join(lines[117:142])


def test_no_private_names():
    text = _section().lower()
    for word in ("bin" + "ho", "bin" + "ho tech", "ja" + "mes", "mul" + "roy"):
        assert word not in text


def test_generic_second_pc():
    text = _section()
    assert "second PC" in text
    assert "remoteHost" in text
