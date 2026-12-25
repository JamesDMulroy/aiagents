from pathlib import Path
import re


SOURCE = Path(__file__).resolve().parents[1] / "bin" / "queue.ps1"


def test_pack_output_bounds():
    source = SOURCE.read_text(encoding="utf-8")
    pack = re.search(r"(?ms)^\s*'pack'\s*\{(.*?)^\s*'stop'\s*\{", source)
    assert pack, "pack command branch not found"
    body = pack.group(1)

    assert re.search(r"function\s+Limit\s*\([^)]*\)\s*\{[^}]*\+\s*'\s*\[cut\]'", body)
    assert re.search(r"Limit\s*\(\(Get-Content\s+-Raw\s+-LiteralPath\s+\$briefPath\)\s+-replace\s+'\\s\+',\s*' '\s*\)\s*600\s*\)", body)
    assert re.search(r"Limit\s+@\(\$p\.notes\)\[-1\]\s+300", body)
    assert re.search(r'Limit\s+\(\$out\s+-join\s+"`n"\)\s+\(\$MaxChars\s*\+\s*\$DiffChars\)', body)
