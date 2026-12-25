from pathlib import Path


SRC = Path(__file__).parent / "hooks-engine.integration.py"


def test_person_folder_removed_and_exe_from_settings():
    text = SRC.read_text(encoding="utf-8")

    assert "Users\\" + "ja" + "mes" not in text
    assert "ja" + "mes" not in text.lower()
    assert "codexExe" in text
    assert "aia_settings" in text
    assert "shutil.which" in text
    assert "Set codexExe in config.json or put codex on PATH" in text
