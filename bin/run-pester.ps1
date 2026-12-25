# Runs one Pester 5 test file as a piece check and exits non-zero on any failure.
# A check string cannot hold a dollar sign, and Windows ships Pester 3.4 beside 5,
# so checks call this file instead of Invoke-Pester:
#   pwsh -NoProfile -File bin/run-pester.ps1 -Path tests/Queue.Tests.ps1 -Filter *AutoAccept*
#   pwsh -NoProfile -File bin/run-pester.ps1 -Path tests/New.Tests.ps1 -CollectOnly
param(
    [Parameter(Mandatory)][string]$Path,
    [string]$Filter,
    [switch]$CollectOnly
)
$ErrorActionPreference = 'Stop'
Import-Module Pester -MinimumVersion 5.0 -ErrorAction Stop
$config = New-PesterConfiguration
$config.Run.Path = $Path
$config.Run.PassThru = $true
$config.Run.SkipRun = [bool]$CollectOnly
$config.Output.Verbosity = 'None'
$config.TestResult.Enabled = $false
if ($Filter) { $config.Filter.FullName = $Filter }
$result = Invoke-Pester -Configuration $config
if ($null -eq $result) { "no result for $Path"; exit 1 }
if ($CollectOnly) {
    # test-first pieces only have to load: a file that finds no test is a failure
    if ($result.TotalCount -lt 1) { "no tests found in $Path"; exit 1 }
    "collected $($result.TotalCount) tests"; exit 0
}
# the reason goes out with the name: a worker that only sees the name repeats the same mistake
function Get-FailureReason {
    param($Item)
    $text = (@($Item.ErrorRecord) | Select-Object -First 1 | ForEach-Object { [string]$_.Exception.Message }) -replace '\s+', ' '
    if (-not $text) { return }
    $end = [Math]::Min(300, $text.Length)
    if ($end -lt $text.Length -and [char]::IsHighSurrogate($text[$end - 1]) -and
        [char]::IsLowSurrogate($text[$end])) {
        $end--
    }
    '  why: ' + $text.Substring(0, $end)
}
foreach ($c in @($result.Containers | Where-Object { $_.Result -eq 'Failed' -and @($_.ErrorRecord).Count }) | Select-Object -First 2) {
    "FAILED TO LOAD: $($c.Item)"; Get-FailureReason $c
}
foreach ($t in @($result.Failed) | Select-Object -First 5) { "FAILED: $($t.ExpandedPath)"; Get-FailureReason $t }
"passed $($result.PassedCount) failed $($result.FailedCount) of $($result.TotalCount)"
# a check that ran no test must not pass (a filter that matches nothing leaves PassedCount at 0)
if ($result.FailedCount -gt 0 -or $result.PassedCount -lt 1 -or $result.Result -ne 'Passed') { exit 1 }
exit 0
