"""Exercise only the elapsed-time formatting function, not the host."""
import json
from pathlib import Path
import shutil
import subprocess

import pytest


@pytest.mark.skipif(not shutil.which("pwsh"), reason="PowerShell is unavailable")
def test_age_labels_use_whole_elapsed_units(tmp_path):
    source = Path(__file__).resolve().parents[1] / "statusline" / "claude.ps1"
    fixture = tmp_path / "age.ps1"
    fixture.write_text("""
param([string]$Source)
$ErrorActionPreference = 'Stop'
$t=$null; $e=$null
$a=[System.Management.Automation.Language.Parser]::ParseFile($Source,[ref]$t,[ref]$e)
if($e.Count){throw 'fixture source parse failure'}
$def=$a.Find({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
                         $n.Name -ceq 'AgeStr'},$true)
. ([scriptblock]::Create($def.Extent.Text))
@(AgeStr 59; AgeStr 60; AgeStr 99; AgeStr 5400; AgeStr 129600; AgeStr 172800) |
    ConvertTo-Json -Compress
""")
    result = subprocess.run(
        ["pwsh", "-NoProfile", "-NonInteractive", "-File", str(fixture), "-Source", str(source)],
        text=True, capture_output=True, timeout=15, check=True,
    )
    assert json.loads(result.stdout) == ["59s", "1m", "1m", "1h", "1d", "2d"]
