from pathlib import Path


SOURCE = Path(__file__).parents[1] / "src" / "agents.ps1"


def _function_body(source: str, name: str) -> str:
    start = source.index(f"function {name}")
    next_function = source.find("\nfunction ", start + 1)
    return source[start:] if next_function == -1 else source[start:next_function]


def test_snapshot_write_uses_v2_schema_and_slim_agents():
    body = _function_body(SOURCE.read_text(encoding="utf-8-sig"), "_ai-snapshot-write")

    assert "naming_schema = 2" in body
    assert "agents = @($slim)" in body


def test_snapshot_read_requires_v2_schema_and_iterates_agents_array():
    body = _function_body(SOURCE.read_text(encoding="utf-8-sig"), "_ai-snapshot-read")

    assert "$doc.naming_schema -ne 2" in body
    assert "foreach ($a in @($doc.agents))" in body
