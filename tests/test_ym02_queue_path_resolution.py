from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_resolve_queue_handles_explicit_paths_and_bare_names():
    source = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    resolver = re.search(r"(?is)function\s+Resolve-Queue\s*\{(.*?)\n\$Q\s*=\s*Resolve-Queue", source)

    assert resolver, "Resolve-Queue function not found"
    body = resolver.group(1)

    assert re.search(r"-match\s+['\"][^'\"]*[\\/][^'\"]*['\"]", body), (
        "Resolve-Queue must detect slash or backslash in an explicit path"
    )
    assert re.search(r"\[IO\.Path\]::GetFullPath\s*\(\s*\$Name\s*\)", body), (
        "explicit queue paths must be normalized with [IO.Path]::GetFullPath"
    )
    assert re.search(
        r"Join-Path\s+\$env:LOCALAPPDATA\s+['\"]AIAgents\\queues\\\$Name['\"]",
        body,
    ), "bare queue names must resolve under LOCALAPPDATA\\AIAgents\\queues"
