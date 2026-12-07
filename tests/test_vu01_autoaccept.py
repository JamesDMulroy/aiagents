from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]
SUCCESS_ROUTE_PATTERN = (
    r"0\s*\{\s*if\s*\(\s*\$P\.autoAccept\s*-and\s*\$P\.id\s*-match\s*'PLAN'\s*\)"
    r"\s*\{\s*'accepted'\s*\}\s*else\s*\{\s*'done'\s*\}\s*\}"
)


def test_complete_piece_routes_success_by_auto_accept():
    script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    complete_piece = script[script.index("function Complete-Piece"):]

    assert re.search(
        SUCCESS_ROUTE_PATTERN,
        complete_piece,
    )


def test_success_route_pattern_requires_planner_check():
    old_text = "0 { if ($P.autoAccept) { 'accepted' } else { 'done' } }"
    new_text = "0 { if ($P.autoAccept -and $P.id -match 'PLAN') { 'accepted' } else { 'done' } }"

    assert re.search(SUCCESS_ROUTE_PATTERN, old_text) is None
    assert re.search(SUCCESS_ROUTE_PATTERN, new_text)
