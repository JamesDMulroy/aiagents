from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_release_resets_fields_appends_optional_note_and_records_release():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    release = script[
        script.index("    'release' {") : script.index("    'remove' {")
    ]

    assert re.search(r"\$s\s+-notin\s+'held',\s*'failed'", release), (
        "release must permit only held and failed pieces"
    )
    assert re.search(r"\$p\.attempts\s*=\s*0", release), (
        "release must reset attempts to zero"
    )
    assert re.search(r"\$p\.step\s*=\s*0", release), (
        "release must reset step to zero"
    )
    assert re.search(r"if\s*\(\$Note\)\s*\{\s*\$p\.notes\s*=\s*@\(if\s*\(\$p\.notes\)\s*\{\s*\$p\.notes\s*\}\)\s*\+\s*\$Note\s*\}", release), (
        "release must append Note when provided"
    )
    assert re.search(r"Save-Piece\s+\$s\s+\$p", release), (
        "release must save the updated piece"
    )
    assert re.search(r"Move-Piece\s+\$Id\s+\$s\s+pending", release), (
        "release must move the piece to pending"
    )
    assert re.search(r"Write-QueueEvent\s+@\{\s*event\s*=\s*'released'", release), (
        "release must write the released event"
    )
