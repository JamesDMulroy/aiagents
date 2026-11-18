# Piece-gate shim (claude): blocks headless runs started by an AI unless they come through bin\piece.ps1.
# People in a terminal are unaffected. Real claude = next one on PATH outside this folder.
& python -I (Join-Path $PSScriptRoot 'ai_gate_check.py') claude @args
if ($LASTEXITCODE -eq 2) { exit 2 }
$real = Get-Command claude -All -CommandType ExternalScript, Application -ErrorAction SilentlyContinue |
    Where-Object { -not $_.Source.StartsWith($PSScriptRoot, [StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
if (-not $real) { [Console]::Error.WriteLine('claude: not found on PATH'); exit 9009 }
if ($MyInvocation.ExpectingInput) { $input | & $real.Source @args } else { & $real.Source @args }
exit $LASTEXITCODE