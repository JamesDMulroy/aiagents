from pathlib import Path


def test_machine_output_declares_json_array_and_required_verbs():
    source = (Path(__file__).parents[1] / "src" / "cli.ps1").read_text(encoding="utf-8")
    assignment = source.split("machine_output =", 1)[1].split("\n", 1)[0]

    assert "ONE JSON ARRAY" in assignment
    for verb in ("agents", "usage", "jobs", "timer", "cron", "notes", "status", "clean"):
        assert verb in assignment
