from pathlib import Path
import re


def _descendant_function_body() -> str:
    source = (Path(__file__).parents[1] / "src" / "tab.ps1").read_text(encoding="utf-8-sig")
    match = re.search(
        r"function\s+_ai-descendant-pids\s*\{(?P<body>.*?)\n\}",
        source,
        re.DOTALL,
    )
    assert match, "_ai-descendant-pids function was not found"
    return match.group("body")


def test_TX10_descendant_pid_safety_guards_are_in_function_body():
    body = _descendant_function_body()

    assert re.search(r"\$cid\s*-le\s*4", body)
    assert re.search(r"\$set\.ContainsKey\(\$cid\)", body)
    assert re.search(
        r"\$c\.CreationDate\s*-lt\s*\$parent\.CreationDate\s*\)\s*\{\s*continue",
        body,
        re.DOTALL,
    )
