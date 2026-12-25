from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "src" / "agents.ps1"


def _built_in_rules_text() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(
        r"\$script:AiAgentRulesBuiltIn\s*=\s*@\((.*?)\n\)\s*\n\s*\$script:AiShellNames",
        source,
        re.DOTALL,
    )
    assert match, "built-in agent rules block not found"
    return match.group(1)


def test_built_in_agent_rules_include_required_brands():
    rules = _built_in_rules_text()
    for brand in ("claude", "codex", "gemini", "ai?"):
        assert re.search(rf"Brand\s*=\s*'{re.escape(brand)}'", rules)


def test_claude_helper_marker_is_mcp_server_rule():
    rules = _built_in_rules_text()
    claude = re.search(
        r"@\{\s*Brand\s*=\s*'claude'.*?(?=\n\s*@\{|\Z)",
        rules,
        re.DOTALL,
    )
    assert claude, "Claude built-in rule not found"
    assert 'Helper= \'claude(\\.exe)?"?\\s+mcp\\s+serve\\b\'' in claude.group(0)
