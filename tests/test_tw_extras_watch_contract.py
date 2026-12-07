from pathlib import Path
import re


SOURCE = Path(__file__).parents[1] / "src" / "extras.ps1"


def watch_source() -> str:
    source = SOURCE.read_text(encoding="utf-8")
    match = re.search(
        r"function\s+Watch-AiCommand\s*\{(?P<body>.*?)(?=\n\}\s*\n\n# ---)",
        source,
        re.DOTALL,
    )
    assert match, "Watch-AiCommand was not found"
    return match.group("body")


def test_watch_declares_diff_and_iterations_parameters():
    body = watch_source()
    assert re.search(r"\[switch\]\s*\$Diff\b", body)
    assert re.search(r"\[int\]\s*\$Iterations\s*=\s*0\b", body)


def test_watch_stops_positive_iterations_at_requested_count():
    body = watch_source()
    assert re.search(
        r"\$Iterations\s*-gt\s*0\s*-and\s*\$n\s*-ge\s*\$Iterations",
        body,
    )


def test_watch_emits_only_when_diff_is_disabled_or_output_changed():
    body = watch_source()
    assert re.search(r"if\s*\(\s*-not\s*\$Diff\s*-or\s*\$out\s*-ne\s*\$last\s*\)", body)
