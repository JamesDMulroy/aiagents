from pathlib import Path


def test_json_branch_serializes_result_rows_with_depth_five():
    source = (Path(__file__).parents[1] / "bin" / "token-report.ps1").read_text(
        encoding="utf-8"
    )

    assert "$Json" in source
    assert "ConvertTo-Json -InputObject @($resultRows) -Depth 5" in source
