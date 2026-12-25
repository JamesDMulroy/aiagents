from pathlib import Path


def test_get_ai_top_json_branch_uses_array_depth_and_otherwise_returns_top():
    source = (Path(__file__).parents[1] / "src" / "extras.ps1").read_text(
        encoding="utf-8"
    )

    assert 'if ($Json) { return (ConvertTo-Json -InputObject @($top) -AsArray -Depth 3) }' in source
    assert "    return $top\n}\n\nfunction Show-AiTop" in source
