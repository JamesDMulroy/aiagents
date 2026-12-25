from pathlib import Path


REASONS = ("low", "starved", "noslot", "review", "failed", "held", "dead", "stalled", "harness")


def test_get_signal_emits_all_watch_reasons_and_guide_documents_them():
    root = Path(__file__).parents[1]
    queue_script = (root / "bin" / "queue.ps1").read_text(encoding="utf-8")
    guide = (root / "docs" / "QUEUE.md").read_text(encoding="utf-8")

    signal_block = queue_script.split("function Get-Signal", 1)[1].split("switch ($Command)", 1)[0]
    for reason in REASONS:
        assert f"$r += '{reason}'" in signal_block
        assert f"- `{reason}`:" in guide
