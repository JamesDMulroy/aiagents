from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_jimmy_missing_model_defaults_and_updates_bound_parameters():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert re.search(
        r"if\s*\(\$To\s*-eq\s*'jimmy'\s*-and\s*-not\s*\$Model\)\s*\{\s*"
        r"\$Model\s*=\s*'llama3\.1-8b'\s*;\s*"
        r"\$PSBoundParameters\['Model'\]\s*=\s*\$Model\s*\}",
        source,
    )
