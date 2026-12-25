from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_cj_and_cf_require_named_effort_with_allowed_values():
    piece_script = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert "$To -in 'cj', 'cf'" in piece_script
    assert "$PSBoundParameters.ContainsKey('Effort')" in piece_script
    assert "-Effort <minimal|low|medium|high|xhigh>" in piece_script
