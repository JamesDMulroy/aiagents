"""An empty lock file may already have a kernel owner; covers: 0.P7."""
import os, subprocess, sys
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
@pytest.mark.skipif(os.name!='nt',reason='Windows byte-range locking regression')
def test_empty_file_with_live_kernel_owner_returns_contention(tmp_path):
 import msvcrt
 path=tmp_path/'empty.lock'
 code="import importlib.util,sys\ns=importlib.util.spec_from_file_location('fleet_lock',sys.argv[1]);m=importlib.util.module_from_spec(s);s.loader.exec_module(m)\nwith m.fleet_lock(sys.argv[2]) as acquired: print(acquired)\n"
 with path.open('w+b') as owner:
  msvcrt.locking(owner.fileno(),msvcrt.LK_NBLCK,1)
  try:
   p=subprocess.run([sys.executable,'-c',code,str(ROOT/'bin/fleet-lock.py'),str(path)],capture_output=True,text=True,creationflags=subprocess.CREATE_NO_WINDOW)
   assert p.returncode==0,p.stderr
   assert p.stdout.strip()=='False'
  finally:
   owner.seek(0);msvcrt.locking(owner.fileno(),msvcrt.LK_UNLCK,1)
