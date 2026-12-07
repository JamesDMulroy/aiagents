"""Keep routing advice aligned with piece.ps1's worker interface."""

import json
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_documented_worker_aliases_match_piece_gate_and_ladders_use_worker_model():
    docs = (ROOT / "docs/AI-ROUTING.md").read_text(encoding="utf-8")
    gate = (ROOT / "bin/piece.ps1").read_text(encoding="utf-8")
    routing = json.loads((ROOT / "config/routing.default.json").read_text(encoding="utf-8"))

    match = re.search(r"\[ValidateSet\(([^)]*)\)\]\[string\]\$To", gate)
    assert match, "piece.ps1 -To ValidateSet is not recognizable"
    accepted = set(re.findall(r"'([^']+)'", match.group(1)))

    advice = docs.split("## 3.", 1)[0] + docs.split("## 7.", 1)[-1]
    aliases = {"oc", "cj", "cf", "jimmy"}
    mentioned = aliases.intersection(re.findall(r"\b(?:oc|cj|cf|jimmy)\b", advice))
    assert mentioned <= accepted, f"routing advice uses unsupported gate workers: {mentioned - accepted}"

    help_text = routing["_help"]
    assert '"worker:model"' in help_text
    assert re.search(r'"ladder"\s*:\s*\[', json.dumps(routing["levels"]))
    for level in routing["levels"].values():
        assert isinstance(level["ladder"], list)
        for entry in level["ladder"]:
            assert isinstance(entry, str) and re.fullmatch(r"[^:]+:[^:]+", entry), entry
