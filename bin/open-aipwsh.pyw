# SUPERSEDED by the AI PowerShell desktop app (Tauri). This WT-skin launcher still works but is the old version.
"""Open one native AI PowerShell tab with its footer in one Terminal command.

pythonw.exe is a GUI-subsystem launcher. Neither it nor its wt.exe child opens
an extra console; Windows Terminal itself is the requested visible UI.
"""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import traceback
import uuid


ROOT = Path(__file__).resolve().parent.parent
PWSH = Path(os.environ["ProgramFiles"]) / "PowerShell" / "7" / "pwsh.exe"
WT = Path(os.environ["LOCALAPPDATA"]) / "Microsoft" / "WindowsApps" / "wt.exe"
NODE = Path(os.environ["ProgramFiles"]) / "nodejs" / "node.exe"


def command(window: str, admin: bool, panel_size: float, token: str) -> list[str]:
    profile = "AI PowerShell (Admin)" if admin else "AI PowerShell"
    footer_profile = "AI PowerShell Footer (Admin)" if admin else "AI PowerShell Footer"
    color = "#A64444" if admin else "#00A899"
    window_id = f"ai-{token}" if window == "new" else window
    return [
        str(WT), "-w", window_id,
        "new-tab", "--profile", profile, "--tabColor", color,
        str(PWSH), "-NoProfile", "-NoLogo", "-NoExit", "-File",
        str(ROOT / "bin" / "aipwsh-init.ps1"), "-NoPanel", "-TabToken", token,
        ";",
        "split-pane", "-H", "--size", format(panel_size, ".2f"),
        "--profile", footer_profile, "--tabColor", color,
        str(NODE), str(ROOT / "bin" / "footer-view.cjs"), "--tab-token", token,
        ";", "move-focus", "up",
    ]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--window", default="new")
    parser.add_argument("--admin", action="store_true")
    parser.add_argument("--panel-size", type=float, default=0.20)
    args = parser.parse_args()
    if not 0.05 < args.panel_size < 0.9:
        raise ValueError("Panel size must be between 0.05 and 0.9")
    token = uuid.uuid4().hex
    result = subprocess.run(
        command(args.window, args.admin, args.panel_size, token),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        creationflags=subprocess.CREATE_NO_WINDOW,
        check=False,
    )
    if result.returncode:
        log = Path(os.environ["LOCALAPPDATA"]) / "AIAgents" / "launch-errors.log"
        log.parent.mkdir(parents=True, exist_ok=True)
        with log.open("ab") as stream:
            stream.write((f"\n{token}: wt exit {result.returncode}\n").encode())
            stream.write(result.stdout)
            stream.write(result.stderr)
    return result.returncode


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:
        log = Path(os.environ.get("LOCALAPPDATA", str(ROOT / ".tmp"))) / "AIAgents" / "launch-errors.log"
        log.parent.mkdir(parents=True, exist_ok=True)
        with log.open("a", encoding="utf-8") as stream:
            traceback.print_exc(file=stream)
        sys.exit(1)
