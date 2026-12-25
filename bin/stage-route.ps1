param(
    [string]$Stage,
    [string]$Kind,
    [string]$ConfigPath,
    [string]$Out,
    [string]$Not
)

if ($Stage -notin @('production', 'qc', 'push', 'verify')) {
    Write-Output 'bad stage (unknown stage)'
    exit 2
}
if ([string]::IsNullOrWhiteSpace($Kind)) {
    Write-Output 'empty Kind (kind required)'
    exit 2
}
if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    Write-Output 'no settings file (settings file not found)'
    exit 2
}

try {
    $settings = Get-Content -LiteralPath $ConfigPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
} catch {
    Write-Output 'bad settings (invalid JSON)'
    exit 2
}
if ($null -eq $settings -or $settings -isnot [pscustomobject]) {
    Write-Output 'bad settings (invalid JSON)'
    exit 2
}
$stageRoutes = $settings.PSObject.Properties['stageRoutes']
if ($null -eq $stageRoutes) {
    Write-Output 'no stageRoutes (Missing setting: stageRoutes)'
    exit 2
}
$stageEntry = $stageRoutes.Value.PSObject.Properties[$Stage]
if ($null -eq $stageEntry) {
    Write-Output 'bad stage (unknown stage)'
    exit 2
}
$kindProperty = $stageEntry.Value.PSObject.Properties[$Kind]
if ($null -eq $kindProperty) {
    $kindProperty = $stageEntry.Value.PSObject.Properties['default']
}
if ($null -eq $kindProperty) {
    Write-Output "no route for $Kind (no route for KIND)"
    exit 2
}
$routes = @($kindProperty.Value)
$skip = @()
foreach ($name in @($Out, $Not)) {
    if ($null -ne $name) {
        $skip += $name.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }
}

$rank = 0
foreach ($route in $routes) {
    $rank++
    if ($null -eq $route -or $route -isnot [pscustomobject] -or
        $route.worker -isnot [string] -or [string]::IsNullOrWhiteSpace($route.worker) -or
        $route.model -isnot [string] -or [string]::IsNullOrWhiteSpace($route.model) -or
        $route.effort -isnot [string] -or [string]::IsNullOrWhiteSpace($route.effort)) {
        Write-Output 'bad route'
        exit 2
    }
    if ($skip -contains $route.worker -or ($skip | Where-Object { $_ -ieq $route.worker })) {
        continue
    }
    $reply = [ordered]@{
        stage = $Stage
        kind = $Kind
        worker = $route.worker
        model = $route.model
        effort = $route.effort
        rank = $rank
    }
    Write-Output ($reply | ConvertTo-Json -Compress)
    exit 0
}

$names = ($routes | ForEach-Object { $_.worker }) -join ', '
Write-Output "no worker left: $names"
exit 3
