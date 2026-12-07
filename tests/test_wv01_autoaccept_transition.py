from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]
SUCCESS_ROUTE_PATTERN = (
    r"0\s*\{\s*if\s*\(\s*\$P\.autoAccept\s*-and\s*\$P\.id\s*-match\s*'PLAN'\s*\)"
    r"\s*\{\s*'accepted'\s*\}\s*else\s*\{\s*'done'\s*\}\s*\}"
)


def test_complete_piece_autoaccept_transition_and_event_flag():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    complete_piece = script[script.index("function Complete-Piece"):]

    assert re.search(
        SUCCESS_ROUTE_PATTERN,
        complete_piece,
    ), "successful auto-accepted pieces must enter accepted; others must enter done"
    assert re.search(
        r"(?:Write-QueueEvent\s*|\$event\s*=\s*)@\{[^}]*\bauto\s*=\s*\(\$state\s*-eq\s*'accepted'\)",
        complete_piece,
        re.DOTALL,
    ), "the event auto field must reflect whether the resulting state is accepted"


def test_success_route_pattern_requires_planner_check():
    old_text = "0 { if ($P.autoAccept) { 'accepted' } else { 'done' } }"
    new_text = "0 { if ($P.autoAccept -and $P.id -match 'PLAN') { 'accepted' } else { 'done' } }"

    assert re.search(SUCCESS_ROUTE_PATTERN, old_text) is None
    assert re.search(SUCCESS_ROUTE_PATTERN, new_text)
