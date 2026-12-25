from pathlib import Path


SRC = Path(__file__).parent / "lifetime.integration.py"


def test_person_folder_removed_and_paths_computed():
    text = SRC.read_text(encoding="utf-8")

    assert "Users\\" + "ja" + "mes" not in text
    assert "ja" + "mes" not in text.lower()
    assert "C:\\" + "Work\\Shared" not in text
    assert "sys.executable" in text
    assert "import sys" in text
    assert "process-lifetime.cs" in text
    assert "__file__" in text
    assert "parents[1]" in text
