import json

from tools.piece_stats import main


def test_main_reports_failed_pieces_by_model(tmp_path, capsys) -> None:
    log_path = tmp_path / "pieces.jsonl"
    records = [
        {"model": "kimi", "result": "fail", "time": "2026-12-01T10:00:00"},
        {"model": "kimi", "result": "fail", "time": "2026-12-01T10:00:00"},
        {"model": "glm", "result": "pass"},
    ]
    log_path.write_text(
        "\n".join(json.dumps(record) for record in records) + "\nnot json\n",
        encoding="utf-8",
    )

    result = main(["--file", str(log_path)])

    assert result == 0
    assert capsys.readouterr().out.splitlines() == [
        "glm 0 ok",
        "kimi 2 STEP-UP",
    ]


def test_main_returns_two_for_missing_file(tmp_path) -> None:
    result = main(["--file", str(tmp_path / "missing.jsonl")])

    assert result == 2
