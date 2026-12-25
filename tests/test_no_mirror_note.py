from pathlib import Path
import re


def test_no_mirror_note():
    root_path = Path(__file__).resolve().parents[1]
    NAME = "bin" + "ho"
    pattern = re.compile(r"(?is)(mirror(ed)?[^.\n]{0,80}" + NAME + r"|" + NAME + r"[^.\n]{0,80}mirror)")
    paths = [root_path / "README.md", *sorted((root_path / "docs").glob("*.md"))]
    for path in paths:
        for line_number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            assert pattern.search(line) is None, f"{path.name}:{line_number} contains an obsolete mirror note"
