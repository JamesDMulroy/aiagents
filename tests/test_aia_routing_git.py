import pathlib

DOC = pathlib.Path(__file__).resolve().parent.parent / "docs" / "AI-ROUTING.md"


def _section():
    lines = DOC.read_text(encoding="utf-8").splitlines()
    return "\n".join(lines[189:230])


def test_no_private_names():
    text = _section().lower()
    for word in (
        "summit" + "flux",
        "bin" + "ho",
        "10.66" + ".",
        "prod" + "-2",
        "forgejo" + " dump",
        ".keys" + "\\",
    ):
        assert word not in text


def test_generic_git_host_setting():
    assert "gitHost" in _section()
