"""Reject shell-association launches before a check can execute."""
import os
from pathlib import Path
import shutil
import subprocess
import pytest

ROOT = Path(__file__).resolve().parents[1]

@pytest.mark.parametrize('command,allowed', [
    ('python.exe -m pytest tests/test_example.py -q', True),
    ('pwsh -NoProfile -NonInteractive -File ./check.ps1', True),
    ('node ./check.mjs', True),
    ('git diff --check', True),
    ('& "C:/Program Files/Tools/check.exe" --verify', True),
    ('Get-Content ./result.json | ConvertFrom-Json', True),
    ('./check.ps1', False),
    ('& "./check.ps1"', False),
    ('./check.py --verify', False),
    ('./result.json', False),
    ('Write-Output ready; ./check.ps1', False),
    ('if ($true) { & ./check.py }', False),
    ('Start-Process ./check.ps1', False),
    ('Invoke-Item ./result.json', False),
    ('cmd.exe /c ./check.ps1', False),
    ('cmd.exe /c "./check.ps1"', False),
    ('cmd.exe /c python.exe ./check.py', True),
    ('./design.kicad_pcb', False),
    ('start ./result.json', False),
    ('& $unknownTarget', False),
    ('Invoke-Expression "./check.ps1"', False),
    ('iex $generatedCommand', False),
    ('cmd.exe /c start ./result.json', False),
    ('cmd.exe /C StArT "" ./check.ps1', False),
    ('cmd.exe /c call ./check.ps1', False),
    ('cmd.exe /c cmd.exe /c start ./result.json', False),
    ('cmd.exe /c cmd.exe /c python.exe ./check.py', True),
    ('cmd.exe /k start ./result.json', False),
    ('cmd.exe /K call ./check.ps1', False),
    ('cmd.exe /k ./check.ps1', False),
    ('cmd.exe /c cmd.exe /k start ./result.json', False),
    ('cmd.exe /k python.exe ./check.py', True),
])
def test_command_validation_without_executing_check(tmp_path, command, allowed):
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
