# Purpose

No program the toolkit starts may open a window or steal focus. These scanners find launches that could.

# Tools

- `bin/launch-scan-text.py`: scan one text for lines that run a file instead of a program.
- `bin/launch-scan-tree.py`: scan a folder tree; `AIA_LAUNCH_SCAN_SUFFIXES` sets comma-separated suffixes, and `AIA_LAUNCH_MAX_BYTES` sets the largest file scanned.
- `bin/launch-report.py`: print scan findings as a report, with optional JSON output.
- `bin/launch-rule.py`: make sure a brief starts with the fixed launch rule; it can read the rule from `AIA_LAUNCH_RULE_FILE`.
- `bin/scan-shell-launch.ps1`: scan one supported shell file using a settings file.
- `bin/scan-node-launch.ps1`: scan one node file using a settings file.

# Rules

- Run programs directly in the hidden shell.
- Start background work only with a hidden window style.
- Python launches use the no-window creation flag.
- Never start a terminal tab or window.
- A detached helper is tagged so cleanup spares it.

# What to do with a finding

Decide if it is a real launch or only usage text. Fix a real launch by naming the program, not the file. Re-run the scanner for that folder and keep the evidence.
