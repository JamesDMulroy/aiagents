import pathlib

DOC = pathlib.Path(__file__).resolve().parent.parent / "docs" / "AI-ROUTING.md"

PRIVATE = (
    "summit" + "flux",
    "bin" + "ho",
    "prod" + "-2",
    "ja" + "mes@",
    "C:\\Wo" + "rk\\Summit",
)


def test_whole_file_has_no_private_words():
    text = DOC.read_text(encoding="utf-8").lower()
    for word in PRIVATE:
        assert word.lower() not in text, word
