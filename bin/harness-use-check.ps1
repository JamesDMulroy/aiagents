param(
  [string] $Ledger,
  [int] $Hours = 4,
  [string[]] $Expect = @(),
  [string] $ConfigPath
)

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
