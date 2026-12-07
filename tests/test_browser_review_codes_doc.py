import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "bin" / "browser-review.py"
DOC = ROOT / "docs" / "BROWSER-REVIEW-CODES.md"


def test_codes_doc_matches_script():
    text = SCRIPT.read_text()
    script_codes = set(
        re.findall(r'"(qc-not-accepted|browser-review-[a-z-]+)"', text)
    )
    doc_text = DOC.read_text()
    doc_codes = set(re.findall(r"^### ([a-z-]+)", doc_text, re.M))
    assert len(script_codes) == 9
    assert script_codes == doc_codes


def test_codes_doc_is_ascii_and_short_lines():
    doc_text = DOC.read_text()
    doc_text.encode("ascii")
    assert all(len(line) <= 160 for line in doc_text.splitlines())
