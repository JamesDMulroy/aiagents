from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ROUTING = ROOT / "docs" / "AI-ROUTING.md"


def _section():
    lines = ROUTING.read_text(encoding="utf-8").splitlines()
    return "\n".join(lines[69:120])


def test_private_words_absent():
    section = _section().lower()
    for word in ("bin" + "ho", "summit" + "flux", ".ke" + "ys\\"):
        assert word not in section


def test_launcher_and_settings_named():
    section = ROUTING.read_text(encoding="utf-8")
    assert "codex-launch.ps1" in section
    assert "jimmyDispatcher" in section
    assert "jimmyKeyFile" in section
