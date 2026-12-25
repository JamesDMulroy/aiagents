from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_pack_options_have_expected_defaults_and_are_documented():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    docs = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    for name, default in (("Tail", 20), ("MaxChars", 2500), ("DiffChars", 4000)):
        assert re.search(rf"\[[^\]]+\]\s*\${name}\s*=\s*{default}\b", script)

    pack_examples = [line for line in docs.splitlines() if "queue.ps1 pack" in line]
    assert pack_examples
    pack_example = "\n".join(pack_examples)
    for option in ("-Tail", "-MaxChars", "-DiffChars"):
        assert option in pack_example
