from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_release_resets_attempt_position_and_requeues_only_held_or_failed():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    release = queue_script[
        queue_script.index("    'release' {"):queue_script.index("    'remove' {")
    ]

    assert re.search(r"\$s\s+-notin\s+'held'\s*,\s*'failed'", release), (
        "release must permit only held and failed pieces"
    )
    assert re.search(r"\$p\.attempts\s*=\s*0", release), (
        "release must reset attempts to zero"
    )
    assert re.search(r"\$p\.step\s*=\s*0", release), (
        "release must reset step to zero"
    )
    assert re.search(r"Save-Piece\s+\$s\s+\$p", release), (
        "release must save the reset piece"
    )
    assert re.search(r"Move-Piece\s+\$Id\s+\$s\s+pending", release), (
        "release must move the piece to pending"
    )
