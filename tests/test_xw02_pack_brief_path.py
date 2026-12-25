from pathlib import Path
import re


ROOT = Path(__file__).parents[1]


def test_pack_resolves_brief_file_under_piece_directory():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")

    pack_branch = re.search(r"(?ms)^    'pack' \{(?P<body>.*?)^    '\w+' \{", script)
    assert pack_branch, "queue.ps1 must define a pack branch"
    body = pack_branch.group("body")
    brief_path = "Join-Path $p.dir $p.briefFile"
    assert body.count(brief_path) == 1, "pack must resolve briefFile under the piece directory"
    assert "Test-Path -LiteralPath $briefPath" in body, "pack must test the resolved brief path"
    assert "Get-Content -Raw -LiteralPath $briefPath" in body, "pack must read the resolved brief path"
