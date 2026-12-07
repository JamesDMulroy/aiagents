from pathlib import Path


CLI_SOURCE = Path(__file__).parents[1] / "src" / "cli.ps1"


def test_visible_cli_entries_are_marked_interactive_and_group_opens_ui():
    source = CLI_SOURCE.read_text(encoding="utf-8")

    for name in ("aitab", "panels", "aipwsh"):
        entry = next(
            line
            for line in source.splitlines()
            if f"name = '{name}'" in line and "group = 'Visible'" in line
        )
        assert "interactive = $true" in entry

    assert "if ($g -eq 'Visible') { '   (opens UI, interactive only)'" in source
