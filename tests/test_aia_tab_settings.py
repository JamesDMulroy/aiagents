import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
TAB = ROOT / "src" / "tab.ps1"


@pytest.fixture(scope="module")
def panel_size_fn():
    text = TAB.read_text(encoding="utf-8")
    m = re.search(r"^function _ai-config-panel-size.*?(?=^function )", text, re.S | re.M)
    if m is None:
        m = re.search(r"^function _ai-config-panel-size.*", text, re.S | re.M)
    assert m, "_ai-config-panel-size not found"
    return m.group(0)


def test_reads_through_get_aisetting(panel_size_fn):
    assert "Get-AiSetting -Name 'panelSize'" in panel_size_fn


def test_no_hand_written_config_read(panel_size_fn):
    assert "config.json" not in panel_size_fn
