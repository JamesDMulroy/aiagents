from pathlib import Path


def test_cli_manifest_is_shared_by_help_and_capabilities():
    source = (Path(__file__).parents[1] / "src" / "cli.ps1").read_text(
        encoding="utf-8"
    )

    assert "function _ai-cli-manifest" in source
    assert "[ordered]@{" in source
    assert "commands    = $c" in source

    manifest_comments = "\n".join(
        line for line in source.splitlines() if line.lstrip().startswith("#")
    )
    assert "`help`" in manifest_comments
    assert "`capabilities`" in manifest_comments
    assert "ONE table" in manifest_comments
