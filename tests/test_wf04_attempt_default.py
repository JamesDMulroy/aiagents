"""queue.ps1 keeps a default of three attempts per piece."""

import os
import subprocess

QUEUE_PS1 = os.path.abspath(
    os.path.join(os.path.dirname(__file__), "..", "bin", "queue.ps1")
)


def _source():
    with open(QUEUE_PS1, encoding="utf-8") as fh:
        return fh.read()


def test_wf04_attempt_default():
    source = _source()
    assert "[int]$MaxAttempts = 3" in source
    assert "maxAttempts" in source


def test_queue_script_parses_in_pwsh7():
    env = dict(os.environ, QPS1=QUEUE_PS1)
    subprocess.run(
        [
            "pwsh",
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            "$null = [scriptblock]::Create((Get-Content -Raw -LiteralPath $env:QPS1))",
        ],
        env=env,
        check=True,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        timeout=120,
    )
