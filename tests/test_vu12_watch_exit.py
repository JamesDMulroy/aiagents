from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")


def watch_branch():
    match = re.search(r"(?ms)^\s*'watch'\s*\{(.*?)^\s*'pack'\s*\{", SOURCE)
    assert match, "could not locate the watch branch"
    return match.group(1)


def test_watch_once_prints_signals_then_exits_zero():
    branch = watch_branch()
    assert re.search(
        r"if\s*\(\$Once\)\s*\{\s*\$signals\s*\|\s*ForEach-Object\s*\{\s*\$_\s*\|\s*ConvertTo-Json\s+-Compress\s+-Depth\s+4\s*\}\s*;\s*exit\s+0\s*\}",
        branch,
    )


def test_watch_hits_print_hit_signals_then_exits_ten():
    branch = watch_branch()
    assert re.search(
        r"if\s*\(\$hits\.Count\)\s*\{\s*\$hits\s*\|\s*ForEach-Object\s*\{\s*\$_\s*\|\s*ConvertTo-Json\s+-Compress\s+-Depth\s+4\s*\}\s*;\s*exit\s+10\s*\}",
        branch,
    )


def test_watch_deadline_without_hits_prints_quiet_then_exits_zero():
    branch = watch_branch()
    assert re.search(
        r"if\s*\(\$deadline\s*-and\s*\[DateTime\]::UtcNow\s*-ge\s*\$deadline\)\s*\{\s*'quiet'\s*;\s*exit\s+0\s*\}",
        branch,
    )
