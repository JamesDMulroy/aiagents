import os
import shutil
import subprocess
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]


@pytest.mark.parametrize('command, allowed', [
    ('wt.exe -w 0 new-tab pwsh', False),
    ('wt new-tab', False),
    ('explorer.exe C:/Work', False),
    ('explorer .', False),
    ('wscript.exe run-hidden.vbs x.ps1', False),
    ('cscript x.vbs', False),
    ('mshta.exe x.hta', False),
    ('Write-Output ok; wt.exe split-pane', False),
    ('wscript.exe //B tools/run-hidden.vbs x.ps1', True),
    ('cscript //B //Nologo x.vbs', True),
    ('pwsh -NoProfile -WindowStyle Hidden -File ./x.ps1', True),
    ('python.exe -m pytest -q', True),
    ('git diff --check', True),
])
def test_window_command_validation_without_executing_check(tmp_path, command, allowed):
    helper = ROOT / 'bin/check-command.ps1'
    assert helper.is_file(), 'Missing check command validator'
    script = tmp_path / 'validate.ps1'
    script.write_text('''$ErrorActionPreference='Stop'
. $env:CHECK_VALIDATOR
try { Assert-CheckCommandSafe $env:CHECK_CANDIDATE; 'ALLOWED' }
catch { 'REFUSED'; [Console]::Error.WriteLine($_.Exception.Message); exit 2 }
''', encoding='utf-8')
    result = subprocess.run([shutil.which('pwsh') or 'pwsh', '-NoProfile', '-NonInteractive', '-File', str(script)],
        env=dict(os.environ, CHECK_VALIDATOR=str(helper), CHECK_CANDIDATE=command),
        capture_output=True, text=True, creationflags=subprocess.CREATE_NO_WINDOW if os.name == 'nt' else 0)
    assert result.returncode == (0 if allowed else 2), result.stdout + result.stderr
    assert ('ALLOWED' if allowed else 'REFUSED') in result.stdout
