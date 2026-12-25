"""Execute result decisions without launching a model or changing live state."""
import json
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def decide(tmp_path, cases):
    inputs = tmp_path / 'cases.json'
    inputs.write_text(json.dumps(cases), encoding='utf-8')
    script = tmp_path / 'probe.ps1'
    script.write_text('''param($Source,$Cases)
$ErrorActionPreference='Stop'
$ast=[Management.Automation.Language.Parser]::ParseFile($Source,[ref]$null,[ref]$null)
foreach($name in 'Resolve-PieceCapResult','Get-PieceFinalResult') {
 $f=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true)
 if(-not $f){throw "Missing decision function $name"}
 Invoke-Expression $f.Extent.Text
}
$results=@(foreach($case in (Get-Content -Raw $Cases | ConvertFrom-Json -AsHashtable)) {
 $args=$case.arguments
 & $case.function @args
})
ConvertTo-Json -InputObject $results -Depth 8 -Compress
''', encoding='utf-8')
    p = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File',
                        str(script), str(ROOT / 'bin/piece.ps1'), str(inputs)],
                       capture_output=True, text=True,
                       creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    assert p.returncode == 0, p.stdout + p.stderr
    return json.loads(p.stdout)
