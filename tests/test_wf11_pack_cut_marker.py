from pathlib import Path
import re


SOURCE = Path(__file__).resolve().parents[1] / "bin" / "queue.ps1"


def test_pack_cut_marker_and_default_limit():
    source = SOURCE.read_text(encoding="utf-8")
    pack = re.search(r"(?ms)^\s*'pack'\s*\{(.*?)^\s*'stop'\s*\{", source)
    assert pack, "pack command branch not found"
    body = pack.group(1)

    assert re.search(r"\[int\]\$MaxChars\s*=\s*2500", source)
    assert re.search(
        r"function\s+Limit\s*\(\[string\]\$s,\s*\[int\]\$n\)\s*\{\s*if\s*\(\$s\.Length\s*-gt\s*\$n\)\s*\{\s*\$s\.Substring\(0,\s*\$n\)\s*\+\s*'\s*\[cut\]'\s*\}\s*else\s*\{\s*\$s\s*\}\s*\}",
        body,
    )
