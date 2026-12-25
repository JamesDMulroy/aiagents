param(
  [string] $LogFile,
  [string] $Now,
  [string] $Ledger,
  [int] $Hours = 4,
  [string[]] $Expect = @(),
  [string] $ConfigPath
)

# Explicit time-window mode is deterministic. Keep the interactive ledger
# mode for existing callers using -Ledger, -Expect and -Hours.
if ($PSBoundParameters.ContainsKey('LogFile') -or $PSBoundParameters.ContainsKey('Now')) {
  $ErrorActionPreference = 'Stop'
  try {
    if (!$LogFile -or !(Test-Path -LiteralPath $LogFile -PathType Leaf)) { throw 'LogFile must exist' }
    if (!$ConfigPath -or !(Test-Path -LiteralPath $ConfigPath -PathType Leaf)) { throw 'ConfigPath must exist' }
    $style = [Globalization.DateTimeStyles]::AssumeUniversal
    $culture = [Globalization.CultureInfo]::InvariantCulture
    try { $end = [datetimeoffset]::Parse($Now, $culture, $style) } catch { throw 'Now must be a date' }
    try { $cfg = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json } catch { throw 'ConfigPath must contain valid JSON' }
    foreach ($key in 'workerKey','timeKey') {
      if ($cfg.$key -isnot [string] -or !$cfg.$key.Trim()) { throw "$key must be a nonempty string" }
    }
    foreach ($key in 'windowHours','minPieces') {
      if ($cfg.$key -isnot [ValueType] -or $cfg.$key -is [bool] -or [double]$cfg.$key -le 0) { throw "$key must be positive" }
    }
    if ($cfg.workers -isnot [array] -or !$cfg.workers.Count) { throw 'workers must be a nonempty array' }
    $counts = [ordered]@{}
    $configuredName = @{}
    foreach ($worker in $cfg.workers) {
      if ($worker -isnot [string] -or !$worker.Trim() -or $counts.Contains($worker)) { throw 'workers must be unique names' }
      $counts[$worker] = 0
      $configuredName[$worker] = $worker
    }
    $start = $end.AddHours(-[double]$cfg.windowHours)
    foreach ($line in [IO.File]::ReadLines((Get-Item -LiteralPath $LogFile).FullName)) {
      try {
        $row = ConvertFrom-Json -InputObject $line
        $worker = $row.($cfg.workerKey)
        if ($worker -isnot [string] -or !$counts.Contains($worker)) { continue }
        $value = $row.($cfg.timeKey)
        # JSON can materialize a zone-less ISO string as a DateTime. Treat it
        # like the corresponding input string rather than applying the host offset.
        if ($value -is [datetime] -and $value.Kind -eq [DateTimeKind]::Unspecified) {
          $value = [datetime]::SpecifyKind($value, [DateTimeKind]::Utc)
        }
        $time = if ($value -is [datetime]) { [datetimeoffset]$value } else { [datetimeoffset]::Parse($value, $culture, $style) }
        if ($time -ge $start -and $time -le $end) { $counts[$configuredName[$worker]]++ }
      } catch { continue }
    }
    $unused = @($cfg.workers | Where-Object { $counts[$_] -lt $cfg.minPieces })
    [ordered]@{ unused = $unused; counts = $counts } | ConvertTo-Json -Compress
    exit [int]($unused.Count -gt 0)
  } catch { $_.Exception.Message; exit 2 }
}

if ($PSBoundParameters.ContainsKey('ConfigPath')) {
  try {
    $config = Get-Content -LiteralPath $ConfigPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if (-not $PSBoundParameters.ContainsKey('Ledger') -and $null -ne $config.ledger) {
      $Ledger = [string]$config.ledger
    }
    if (-not $PSBoundParameters.ContainsKey('Hours') -and $null -ne $config.hours) {
      $Hours = [int]$config.hours
    }
    if (-not $PSBoundParameters.ContainsKey('Expect') -and $null -ne $config.expect) {
      $Expect = [string[]]$config.expect
    }
  } catch {
    'ConfigPath must contain valid JSON'
    exit 2
  }
}

if ([string]::IsNullOrWhiteSpace($Ledger)) {
  $Ledger = Join-Path $env:LOCALAPPDATA 'AIAgents/pieces.jsonl'
}

$utcNow = [datetime]::UtcNow
$cutoff = $utcNow.AddHours(-$Hours)
$counts = [ordered]@{}
$expectedNames = [System.Collections.Generic.List[string]]::new()

foreach ($expectEntry in @($Expect)) {
  foreach ($name in ([string]$expectEntry -split ',')) {
    if (-not [string]::IsNullOrWhiteSpace($name)) {
      $trimmedName = $name.Trim()
      if (-not $expectedNames.Contains($trimmedName)) {
        $expectedNames.Add($trimmedName)
      }
    }
  }
}

if (-not [string]::IsNullOrWhiteSpace($Ledger) -and (Test-Path -LiteralPath $Ledger -PathType Leaf)) {
  foreach ($line in @(Get-Content -LiteralPath $Ledger)) {
    if ([string]::IsNullOrWhiteSpace($line)) {
      continue
    }

    try {
      $row = $line | ConvertFrom-Json -ErrorAction Stop
    } catch {
      # WHY: malformed JSONL records must not prevent the tolerant ledger scan.
      continue
    }

    if ($null -eq $row -or [string]::IsNullOrWhiteSpace([string]$row.to)) {
      continue
    }

    $timestampValue = if ($null -ne $row.PSObject.Properties['timestamp']) {
      $row.timestamp
    } else {
      $row.at
    }
    if ($null -eq $timestampValue) {
      continue
    }

    try {
      if ($timestampValue -is [datetime] -or $timestampValue -is [datetimeoffset]) {
        $timestampUtc = ([datetimeoffset]$timestampValue).UtcDateTime
      } else {
        $timestampUtc = [datetimeoffset]::Parse(
          [string]$timestampValue,
          [Globalization.CultureInfo]::InvariantCulture,
          [Globalization.DateTimeStyles]::RoundtripKind
        ).UtcDateTime
      }
    } catch {
      # WHY: an invalid timestamp cannot qualify, so it is safely ignored.
      continue
    }

    if ($timestampUtc -lt $cutoff) {
      continue
    }

    $worker = [string]$row.to
    if (-not $counts.Contains($worker)) {
      $counts[$worker] = 0
    }
    $counts[$worker]++
  }
}

foreach ($name in $expectedNames) {
  if (-not $counts.Contains($name)) {
    $counts[$name] = 0
  }
}

foreach ($worker in $counts.Keys) {
  '{0}: {1}' -f $worker, $counts[$worker]
}

foreach ($name in $expectedNames) {
  if ($counts[$name] -eq 0) {
    'UNUSED: {0}' -f $name
  }
}

exit 0
