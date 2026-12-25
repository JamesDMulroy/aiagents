# Headless OpenCode Go run for any AI or script (no profile needed):
#   (headless coding runs: use piece.ps1 -To oc; -Prompt here is refused)
#   pwsh -NoProfile -File ...\oc-run.ps1 -List        (models, allowances, links)
#   pwsh -NoProfile -File ...\oc-run.ps1 -Usage       (plan 5h/weekly/monthly % used + resets; add -Json)
# From Git Bash add `< /dev/null`. Exit code = opencode's. See docs\AI-ROUTING.md.
param(
    [string]$Model = 'kimi',
    [string]$Prompt,
    [string]$PromptFile,
    [string]$Dir,
    [string]$Session,
    [string]$Title,
    [switch]$Json,
    [switch]$List,
    [switch]$Usage
)
. (Join-Path $PSScriptRoot 'opencode-launch.ps1')
if ($List) { oc-models; exit 0 }
if ($Usage) { if ($Json) { oc-usage -Json } else { oc-usage -Tokens }; exit 0 }
# Headless prompts go through the piece gate (file cap, check, step/token caps, ledger).
# Direct whole-job runs burned the OpenCode weekly cap in a day (2026-11-14).
if ($Prompt -or $PromptFile) {
    [Console]::Error.WriteLine("oc-run: headless runs now go through the piece gate:`n  pwsh -NoProfile -File $PSScriptRoot\piece.ps1 -To oc -Model $Model -Dir <repo> -Files <1-3 files> -Check `"<test>`" -BriefFile <brief.md>`nOne small piece per call. See docs\AI-ROUTING.md.")
    exit 2
}
if ($PromptFile) { $Prompt = Get-Content -LiteralPath $PromptFile -Raw }
if (-not $Prompt) { [Console]::Error.WriteLine('oc-run: -Prompt or -PromptFile is required.'); exit 2 }
$p = @{ Model = $Model; Prompt = $Prompt }
foreach ($k in 'Dir', 'Session', 'Title') { if ((Get-Variable $k -ValueOnly)) { $p[$k] = Get-Variable $k -ValueOnly } }
if ($Json) { $p.Json = $true }
try { oc-run @p } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 2 }
exit $LASTEXITCODE
