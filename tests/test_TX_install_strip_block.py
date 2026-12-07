from pathlib import Path
import re


def test_ai_strip_block_handles_case_insensitive_and_truncated_blocks():
    source = (Path(__file__).parents[1] / "install.ps1").read_text(encoding="utf-8")
    function = re.search(
        r"function\s+_ai-strip-block\s*\{(?P<body>.*?)\n\}",
        source,
        re.DOTALL,
    )
    assert function, "_ai-strip-block was not found"
    body = function.group("body")

    assert re.search(r"A\[Ii\]Agents", body)
    replace_calls = re.findall(
        r"\[regex\]::Replace\s*\(.*?(?=\n\s*\$t\s*=|\n\s*return)",
        body,
        re.DOTALL,
    )
    assert len(replace_calls) >= 2
    truncated_call = replace_calls[1]
    assert ">>> A[Ii]Agents >>>" in truncated_call
    assert "<<< A[Ii]Agents <<<" not in truncated_call
