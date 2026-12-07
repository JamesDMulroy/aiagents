param(
    [string]$QueueDir,
    [string]$Settings,
    [string]$Python = 'python'
)

function Write-Notice([string]$Text) { Write-Output $Text }
function Write-Log([string]$Text, [string]$Path) {
    $stamp = (Get-Date).ToUniversalTime().ToString('s') + 'Z'
    $entry = if ($Text.StartsWith('item-close: ')) {
        "$stamp $Text"
    } else {
        "$stamp item-close: $Text"
    }
    Add-Content -LiteralPath $Path -Value $entry
}

if (-not $QueueDir -or -not (Test-Path -LiteralPath $QueueDir -PathType Container)) {
    Write-Notice 'item-close: no queue folder'
    exit 0
}

$settingsData = $null
if (-not $Settings -or -not (Test-Path -LiteralPath $Settings -PathType Leaf)) {
    Write-Notice 'item-close: not configured'
    exit 0
}
try { $settingsData = Get-Content -LiteralPath $Settings -Raw | ConvertFrom-Json } catch {
    Write-Notice 'item-close: not configured'
    exit 0
}

$boardPath = if ($null -ne $settingsData -and $settingsData.PSObject.Properties['board']) { [string]$settingsData.board } else { '' }
$planPath = if ($null -ne $settingsData -and $settingsData.PSObject.Properties['itemPlan'] -and $settingsData.itemPlan) {
    [string]$settingsData.itemPlan
} else { Join-Path $QueueDir 'item-plan.json' }
if (-not $boardPath -or -not (Test-Path -LiteralPath $boardPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $planPath -PathType Leaf)) {
    Write-Notice 'item-close: not configured'
    exit 0
}

$closingDir = Join-Path $QueueDir 'closing'
$logPath = Join-Path $closingDir 'events.log'
$null = New-Item -ItemType Directory -Force -Path $closingDir
$closeScript = Join-Path $PSScriptRoot 'item-close.py'
$pythonCall = @($closeScript, '--queue', $QueueDir, '--plan', $planPath, '--board', $boardPath)
$exitCode = 0
try {
    $lines = @(& $Python @pythonCall 2>&1)
    $exitCode = $LASTEXITCODE
} catch {
    $lines = @($_.Exception.Message)
    $exitCode = 1
}
foreach ($line in $lines) {
    $textLine = [string]$line
    Write-Notice $textLine
    Write-Log $textLine $logPath
}
if ($exitCode -ne 0) {
    $failure = "item-close: failed (exit $exitCode)"
    Write-Notice $failure
    Write-Log $failure $logPath
}
exit 0
