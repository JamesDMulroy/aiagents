"""Run Claude's status-line adapter without creating a console window."""

import os
import shutil
import subprocess
import sys
from pathlib import Path


def main() -> int:
    root = Path(__file__).resolve().parents[1]
    configured = os.environ.get("AIAGENTS_PWSH")
    fallback = Path(os.environ.get("ProgramFiles", "")) / "PowerShell" / "7" / "pwsh.exe"
    pwsh = configured if configured and Path(configured).is_file() else str(fallback) if fallback.is_file() else shutil.which("pwsh.exe") or "pwsh.exe"
    script = root / "statusline" / "claude.ps1"
    startup = subprocess.STARTUPINFO()
    startup.dwFlags |= subprocess.STARTF_USESHOWWINDOW
    startup.wShowWindow = 0
    payload = sys.stdin.buffer.read() if sys.stdin else b""
    result = subprocess.run(
        [str(pwsh), "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", str(script)],
        input=payload,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        startupinfo=startup,
        creationflags=subprocess.CREATE_NO_WINDOW,
        check=False,
    )
    if sys.stdout:
        sys.stdout.buffer.write(result.stdout)
        sys.stdout.buffer.flush()
    if result.stderr:
        if sys.stderr:
            sys.stderr.buffer.write(result.stderr)
            sys.stderr.buffer.flush()
        else:
            log = Path(os.environ.get("LOCALAPPDATA", root / ".tmp")) / "AIAgents" / "claude-statusline.log"
            log.parent.mkdir(parents=True, exist_ok=True)
            with log.open("ab") as stream:
                stream.write(result.stderr)
    return result.returncode


if __name__ == "__main__":
    sys.exit(main())
