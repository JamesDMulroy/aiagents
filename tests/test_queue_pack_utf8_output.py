import json
import os
import subprocess
from pathlib import Path

import pytest

from test_queue_pack_behaviour import PWSH, make_pack_fixture


@pytest.mark.skipif(PWSH is None, reason="PowerShell 7 (pwsh) is required")
def test_pack_output_is_utf8_without_a_console(tmp_path):
    _, queue = make_pack_fixture(tmp_path)
    script = Path(__file__).resolve().parents[1] / "bin" / "queue.ps1"
    record = queue / "done" / "p1.json"
    piece = json.loads(record.read_text(encoding="utf-8"))
    piece["notes"] = ["I’ll check → café"]
    record.write_text(json.dumps(piece, ensure_ascii=False), encoding="utf-8")

    result = subprocess.run(
        [PWSH, "-NoProfile", "-NonInteractive", "-File", str(script), "pack", "-Queue", str(queue),
         "-PackState", "done", "-Id", "p1"],
        capture_output=True,
        timeout=120,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
    )

    assert result.returncode == 0, result.stderr
    text = result.stdout.decode("utf-8", errors="strict")
    assert "I’ll check → café" in text
