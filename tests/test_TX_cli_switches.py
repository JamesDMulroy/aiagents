from pathlib import Path
import re


def test_cli_switch_inventory_contains_required_switches():
    source = (Path(__file__).parents[1] / "src" / "cli.ps1").read_text(
        encoding="utf-8"
    )
    assignment = re.search(
        r"(?m)^\s*\$script:AiCliSwitches\s*=\s*@\(([^)]*)\)", source
    )
    assert assignment is not None, "AiCliSwitches assignment not found"

    switch_names = set(re.findall(r"'([^']*)'|\"([^\"]*)\"", assignment.group(1)))
    switch_names = {single or double for single, double in switch_names}

    assert {"json", "repeat", "passthru", "nogroup", "quiet"} <= switch_names
