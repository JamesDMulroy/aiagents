import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_quota_refusal_names_exhausted_worker_and_routing_next_tier():
    piece_script = (ROOT / "bin" / "piece.ps1").read_text(encoding="utf-8")
    routing_guide = (ROOT / "docs" / "AI-ROUTING.md").read_text(encoding="utf-8")

    next_tier_match = re.search(
        r"\$next\s*=\s*@\{(?P<tiers>[^}]+)\}\s*\[\$To\]",
        piece_script,
        re.DOTALL,
    )
    assert next_tier_match, "quota refusal must define the next tier by worker"

    tiers = dict(re.findall(r"(oc|cc|cf|cj)\s*=\s*'([^']+)'", next_tier_match.group("tiers")))
    routing_next_tier = {
        "oc": "cf or cj",
        "cc": "cj or cf",
        "cf": "cj",
        "cj": "cf",
    }

    refusal_match = re.search(
        r"if \(\$rows\)\s*\{\s*Refuse\s*\(\s*\"(?P<message>.*?\$next\..*?)\"\s*\)",
        piece_script,
        re.DOTALL,
    )
    assert refusal_match, "quota refusal message must include the computed next tier"
    message = refusal_match.group("message")

    # Derive expected tier names from the guide's worker routing descriptions.
    assert "If a tier is exhausted, move up a tier" in routing_guide
    assert "$To" in message
    for worker, next_tier in routing_next_tier.items():
        assert tiers.get(worker) == next_tier
        assert all(name in routing_guide for name in next_tier.replace(" or ", ", ").split(", "))

    for worker, expected in routing_next_tier.items():
        assert re.search(rf"{worker}\s*=\s*'{re.escape(expected)}'", next_tier_match.group("tiers"))
