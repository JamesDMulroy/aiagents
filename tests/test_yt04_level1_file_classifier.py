import json
from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_level1_files_matches_set_route_classifier():
    config = json.loads(
        (ROOT / "config" / "routing.default.json").read_text(encoding="utf-8")
    )
    queue = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")

    expression = config["level1Files"]
    assert expression == r"\.(md|txt|html?|css|json|ya?ml|svg)$"
    assert re.search(
        r"\$files\s*\|\s*Where-Object\s*\{\s*\$_\s*-notmatch\s*\$cfg\.level1Files\s*\}",
        queue,
        re.IGNORECASE,
    ), "Set-Route must use level1Files to classify files for level 1"
    assert re.search(
        r"\$P\.level\s*=\s*if\s*\([^\n]*\)\s*\{\s*3\s*\}\s*\n\s*elseif\s*\(-not\s*\([^\n]*\)\)\s*\{\s*1\s*\}",
        queue,
        re.IGNORECASE,
    ), "Set-Route must assign level 1 when no file fails the configured suffix expression"

    for extension in ("md", "txt", "html?", "css", "json", "ya?ml", "svg"):
        assert extension in expression.split("(", 1)[1].split(")", 1)[0].split("|")
