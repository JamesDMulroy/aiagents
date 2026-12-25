from pathlib import Path
import re


def test_release_resets_retry_progress_before_pending_move():
    source = (Path(__file__).parents[1] / "bin" / "queue.ps1").read_text(
        encoding="utf-8"
    )
    match = re.search(r"(?ms)^\s*'release'\s*\{(.*?)^\s*'remove'\s*\{", source)
    assert match, "release branch not found"
    branch = match.group(1)

    assert re.search(r"\$s\s+-notin\s+'held'\s*,\s*'failed'", branch)
    assert re.search(r"\$p\.attempts\s*=\s*0", branch)
    assert re.search(r"\$p\.step\s*=\s*0", branch)
    assert re.search(r"Move-Piece\s+\$Id\s+\$s\s+pending", branch)
