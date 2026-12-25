import re
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
PSM1 = ROOT / "AIAgents.psm1"
SETTINGS_PS1 = ROOT / "src" / "settings.ps1"


@pytest.fixture(scope="module")
def load_list():
    text = PSM1.read_text(encoding="utf-8")
    m = re.search(r"foreach\s*\(\s*\$f\s+in\s+((?:'[^']+'\s*,\s*)*'[^']+')\s*\)", text)
    assert m, "module load loop not found"
    return re.findall(r"'([^']+)'", m.group(1))


def test_settings_file_exists():
    assert SETTINGS_PS1.is_file()


def test_settings_is_in_load_list(load_list):
    assert "settings.ps1" in load_list


def test_settings_is_first(load_list):
    assert load_list[0] == "settings.ps1"


@pytest.mark.parametrize("later", ["agents.ps1", "accounts.ps1"])
def test_settings_loads_before(load_list, later):
    assert load_list.index("settings.ps1") < load_list.index(later)
