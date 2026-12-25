"""Puts bin/ on the import path so tests can import the helper modules, also in child processes."""

import os
import sys
from pathlib import Path

_BIN = str(Path(__file__).resolve().parents[1] / "bin")
if _BIN not in sys.path:
    sys.path.insert(0, _BIN)
# a test that starts a helper as a child process (python -m <name>) finds it the same way
os.environ["PYTHONPATH"] = os.pathsep.join(p for p in (_BIN, os.environ.get("PYTHONPATH", "")) if p)
