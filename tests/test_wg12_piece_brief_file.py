from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_piece_brief_file_contents_are_checked_for_empty_brief():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    assignment = re.search(
        r"if\s*\(\$BriefFile\)\s*\{\s*\$Brief\s*=\s*Get-Content\s+-LiteralPath\s+\$BriefFile\s+-Raw\s*\}",
        source,
    )
    assert assignment, "BriefFile must populate Brief from the file's raw contents"

    refusal = re.search(r"if\s*\(-not\s+\$Brief\)\s*\{\s*Refuse\s+'no brief \(-Brief or -BriefFile\)\.'\s*\}", source)
    assert refusal, "empty-brief refusal must check the resulting Brief value"
