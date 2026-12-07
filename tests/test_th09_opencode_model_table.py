from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "bin" / "opencode-launch.ps1"


def test_opencode_model_table_shape():
    source = SOURCE.read_text(encoding="utf-8")
    entries = re.findall(
        r"\[pscustomobject\]@\{\s*Key='([^']+)'\;\s*Alias='([^']+)'\;\s*"
        r"Id='([^']+)'\;\s*Limit=(\d+)\;",
        source,
    )

    assert len(entries) == 15
    assert [entry[0] for entry in entries] == [str(number) for number in range(1, 16)]
    assert entries[0][1:] == ("kimi", "kimi-k2.7-code", "180")
    assert entries[-1][1:] == ("mimo", "mimo-v2.6-pro", "60")
