from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_jimmy_cleanup_removes_all_temporary_files_when_present():
    source = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")

    cleanup = re.search(
        r"foreach\s*\(\s*\$tmp\s+in\s+([^)]*jimmyTasks[^)]*)\)\s*\{([^}]*)\}",
        source,
        re.DOTALL,
    )
    assert cleanup, "Could not find the Jimmy temporary-file cleanup loop"

    files, body = cleanup.groups()
    assert re.search(r"\$jimmyTasks\b", files)
    assert re.search(r'"\$jimmyTasks\.result\.json"', files)
    assert re.search(r"\$jimmyCheck\b", files)
    assert re.search(r"if\s*\(\s*\$tmp\s*\)", body)
    assert re.search(r"Remove-Item\s+-LiteralPath\s+\$tmp\s+-ErrorAction\s+SilentlyContinue", body)
