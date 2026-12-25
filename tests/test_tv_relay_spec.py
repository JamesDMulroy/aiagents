from pathlib import Path


def test_tv11_relay_spec_serializes_executable_and_arguments():
    source = (Path(__file__).parents[1] / "src" / "relay.ps1").read_text(
        encoding="utf-8"
    )

    start = source.index("function _ai-relay-spec")
    end = source.index("function _ai-relay-run", start)
    function = source[start:end]

    assert "$list.Add($Exe)" in function
    assert 'foreach ($a in $Arguments) { $list.Add("$a") }' in function
    assert "ConvertTo-Json -InputObject @($list) -Compress" in function
    assert "[Text.Encoding]::UTF8.GetBytes" in function
    assert "[Convert]::ToBase64String" in function
