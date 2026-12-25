"""The real gate refuses association launches before quota/model work begins."""
import os
from pathlib import Path
import shutil
import subprocess
import pytest

ROOT=Path(__file__).resolve().parents[1]

@pytest.mark.parametrize('check,expected',[
    ('./check.ps1','interpreter'),
    ('python.exe -m pytest tests/test_example.py -q','-Budget'),
])
def test_check_validation_precedes_execution_and_budget_gate(tmp_path,check,expected):
    # The deliberately excessive test budget stops valid syntax before any quota
    # lookup or model dispatch. It is not a request to increase an actual budget.
    result=subprocess.run([shutil.which('pwsh') or 'pwsh','-NoProfile','-NonInteractive',
        '-File',str(ROOT/'bin/piece.ps1'),'-To','cj','-Model','test-model','-Effort','medium',
        '-Dir',str(tmp_path),'-Files','example.py','-Brief','Preflight only',
        '-Check',check,'-Budget','999999999'],
        env=dict(os.environ,LOCALAPPDATA=str(tmp_path/'local')),
        capture_output=True,text=True,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name=='nt' else 0)
    assert result.returncode==2,result.stdout+result.stderr
    assert expected.lower() in (result.stdout+result.stderr).lower(),result.stdout+result.stderr
