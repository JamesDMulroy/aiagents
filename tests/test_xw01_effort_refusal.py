from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_cj_cf_effort_refusal_describes_medium_default():
    piece_script = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assert "name the effort: -Effort <minimal|low|medium|high|xhigh>. Default is medium; step up only after two failures." in piece_script
