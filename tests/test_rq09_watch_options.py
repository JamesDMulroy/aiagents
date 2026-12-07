from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[1]


def test_watch_options_are_declared_and_documented_in_example():
    queue_script = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
    queue_docs = (ROOT / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    options = (
        "Also",
        "LowWater",
        "ReviewBatch",
        "ReviewAgeMinutes",
        "StallMinutes",
        "Ignore",
        "TimeoutMinutes",
        "Once",
    )
    parameter_block = queue_script.split("$Gate =", 1)[0]
    watch_example = next(
        line for line in queue_docs.splitlines() if "queue.ps1 watch" in line
    )

    for option in options:
        assert re.search(rf"\${option}\b", parameter_block)
        assert re.search(rf"\-{option}(?:\s|$)", watch_example)
