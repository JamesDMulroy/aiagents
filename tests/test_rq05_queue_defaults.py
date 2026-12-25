from pathlib import Path


QUEUE_SOURCE = Path(__file__).parents[1] / "bin" / "queue.ps1"


def test_queue_parameters_default_priority_and_max_attempts():
    source = QUEUE_SOURCE.read_text(encoding="utf-8")

    assert "[int]$Priority = 50" in source
    assert "[int]$MaxAttempts = 3" in source


def test_add_piece_preserves_defaults_when_keys_are_absent():
    source = QUEUE_SOURCE.read_text(encoding="utf-8")

    assert "if (-not $P.ContainsKey('priority')) { $P.priority = 50 }" in source
    assert "if (-not $P.ContainsKey('maxAttempts')) { $P.maxAttempts = 3 }" in source
