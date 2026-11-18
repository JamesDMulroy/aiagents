# Headless OpenCode info for any AI or script (no profile needed):
#   pwsh -NoProfile -File bin\opencode-usage.ps1 -List      configured models
#   pwsh -NoProfile -File bin\opencode-usage.ps1 [-Json]    plan usage (5h / weekly / monthly)
# Headless coding runs go through bin\piece.ps1 -To opencode.
param([switch]$List, [switch]$Json)
. (Join-Path $PSScriptRoot 'opencode-launch.ps1')
try {
    if ($List) { opencode-models; exit 0 }
    if ($Json) { opencode-usage -Json } else { opencode-usage }
    exit 0
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 2 }
