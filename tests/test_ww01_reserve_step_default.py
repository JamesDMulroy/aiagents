from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_codex_defaults_unbound_max_steps_to_minimum_of_60_and_hard_cap():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(
        r"function\s+Resolve-PieceDefaults\s*\{(?:(?!\n\}).)*?"
        r"if\s*\(\s*\$To\s*-in\s*'cj',\s*'cf'\s*-and\s*"
        r"-not\s+\$Bound\.ContainsKey\('MaxSteps'\)\s*\)\s*\{\s*"
        r"\$MaxSteps\s*=\s*\[Math\]::Min\(60,\s*\$Hard\.Steps\)\s*\}",
        source,
        re.DOTALL,
    )
