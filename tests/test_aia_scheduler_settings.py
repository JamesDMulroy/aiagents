import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
SCHEDULER = ROOT / "src" / "scheduler.ps1"


@pytest.fixture(scope="module")
def config_fn():
    text = SCHEDULER.read_text(encoding="utf-8")
    m = re.search(r"^function _ai-sched-config.*?(?=^function )", text, re.S | re.M)
    if m is None:
        m = re.search(r"^function _ai-sched-config.*", text, re.S | re.M)
    assert m, "_ai-sched-config not found"
    return m.group(0)


@pytest.mark.parametrize("name", ["usageRefreshSec", "keepaliveSec", "minFreeMB"])
def test_reads_through_get_aisetting(config_fn, name):
    assert "Get-AiSetting" in config_fn and "'%s'" % name in config_fn


def test_no_hand_written_config_read(config_fn):
    assert "config.json" not in config_fn
