from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
LAUNCHER = ROOT / "bin" / "opencode-launch.ps1"
SETTINGS = ROOT / "docs" / "SETTINGS.md"


def test_opencode_install_location_is_configurable_and_documented():
    launcher = LAUNCHER.read_text(encoding="utf-8")
    settings = SETTINGS.read_text(encoding="utf-8")

    setting = "opencodeExtraDirs"
    separator = chr(92)
    private_default = "C:" + separator + "Users" + separator + "Bin" + "ho Tech" + separator + "tools" + separator + "opencode"
    assert private_default not in launcher
    assert "Get-AiSetting -Name 'opencodeExtraDirs'" in launcher
    assert setting in settings
