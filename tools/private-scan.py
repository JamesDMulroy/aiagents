"""Scans the tracked files of any repository for private values.

Usage: python tools/private-scan.py --root <repository folder> [--limit N]
Uses the same patterns as tests/test_no_private_literals.py. Prints one line per hit
(file:line:pattern name, never the matched text), then a count. Exit 1 when anything is found.
"""
import argparse
import importlib.util
import subprocess
import sys
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("--root", required=True)
parser.add_argument("--limit", type=int, default=200)
options = parser.parse_args()

source = Path(__file__).resolve().parents[1] / "tests" / "test_no_private_literals.py"
spec = importlib.util.spec_from_file_location("private_literals", source)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

listed = subprocess.run(
    ["git", "ls-files", "-z"], cwd=options.root, capture_output=True, check=True,
    creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
).stdout.decode("utf-8")
hits = module.scan([name for name in listed.split("\0") if name], root=options.root)
for hit in hits[: options.limit]:
    print(hit)
print(f"files={len([n for n in listed.split(chr(0)) if n])} hits={len(hits)}")
sys.exit(1 if hits else 0)
