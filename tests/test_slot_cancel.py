"""Exercise real queue slots with disposable commands and no AI provider."""
import json
import os
from pathlib import Path
import subprocess
import time
import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "bin/queue.ps1"
pytestmark = pytest.mark.skipif(os.name != "nt", reason="Windows job ownership")


@pytest.mark.parametrize("cancel", [True, False])
def test_slot_stop_preserves_boundary(tmp_path, cancel):
    queue = tmp_path / "queue"
    settings = tmp_path / "AIAgents"
    settings.mkdir()
    (settings / "routing.json").write_text('{"qc":{"to":[]}}')
    env = dict(os.environ, LOCALAPPDATA=str(tmp_path), GIT_CEILING_DIRECTORIES=str(tmp_path))
    options = dict(env=env, creationflags=subprocess.CREATE_NO_WINDOW)
    cmd = ["pwsh", "-NonInteractive", "-NoProfile", "-File", str(SCRIPT)]
    args = ["-Queue", str(queue)]
    task = "Set-Content ready yes; 'before stop'; Start-Sleep -Seconds " + ("90" if cancel else "6")
    subprocess.run(cmd + ["add", *args, "-Id", "a", "-ItemId", "test", "-Run", task,
                          "-Dir", str(tmp_path)], check=True, timeout=45, **options)
    args += ["-Slot", "test"]
    slot = subprocess.Popen(cmd + ["work", *args], **options)
    try:
        deadline = time.monotonic() + 50
        while not (tmp_path / "ready").exists():
            assert slot.poll() is None and time.monotonic() < deadline
            time.sleep(.1)
        subprocess.run(cmd + ["stop", *args] + (["-Cancel"] if cancel else []),
                       timeout=30, check=True, **options)
        assert slot.wait(timeout=45) == 0
        target = queue / ("held" if cancel else "done") / "a.json"
        entry = json.loads(target.read_text(encoding="utf-8-sig"))["history"][-1]
        assert "before stop" in Path(entry["log"]).read_text(encoding="utf-8-sig")
        if cancel:
            assert entry["failure"] == "cancelled"
            assert not (queue / "done/a.json").exists()
        else:
            assert entry["rc"] == 0
    finally:
        if slot.poll() is None:
            slot.kill()
            slot.wait()
