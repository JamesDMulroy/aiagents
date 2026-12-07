from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_reserve_model_defaults_unbound_max_steps_to_minimum_of_20_and_hard_cap():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(
        r"function\s+Resolve-PieceDefaults\s*\{(?:(?!\n\}).)*?"
        r"if\s*\(\s*\$Model\s*-eq\s*'gpt-reserve'\s*-and\s*"
        r"-not\s+\$Bound\.ContainsKey\('MaxSteps'\)\s*\)\s*\{\s*"
        r"\$MaxSteps\s*=\s*\[Math\]::Min\(20,\s*\$Hard\.Steps\)\s*\}",
        source,
        re.DOTALL,
    )
