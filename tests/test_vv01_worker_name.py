from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_implicit_default_worker_name_is_refused():
    piece_script = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(r"\[string\]\$To\s*=\s*'oc'", piece_script)
    refusal = re.search(
        r"if\s*\(-not\s+\$PSBoundParameters\.ContainsKey\('To'\)\)\s*\{\s*Refuse\s+'([^']*)'\s*\}",
        piece_script,
    )
    assert refusal is not None
    assert "-To <oc|cj|cf|cc|jimmy>" in refusal.group(1)
