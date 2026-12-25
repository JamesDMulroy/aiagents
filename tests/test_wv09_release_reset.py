from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_release_only_accepts_held_or_failed_and_resets_piece_before_pending():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    release = script[
        script.index("    'release' {") : script.index("    'remove' {")
    ]

    assert re.search(r"\$s\s+-notin\s+'held',\s*'failed'", release)
    assert "$p.attempts = 0" in release
    assert "$p.step = 0" in release
    assert re.search(r"Save-Piece\s+\$s\s+\$p", release)
    assert re.search(r"Move-Piece\s+\$Id\s+\$s\s+pending", release)
