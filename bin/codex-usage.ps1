function ConvertTo-CodexUsageCounters {
    param(
        [Parameter(Mandatory = $true)]
        [object] $Value
    )

    $required = @(
        'input_tokens',
        'cached_input_tokens',
        'output_tokens',
        'reasoning_output_tokens',
        'total_tokens'
    )
    $counters = [ordered]@{}
    foreach ($name in $required) {
        $counterValue = $null
        $hasCounter = $false
        if ($Value -is [System.Collections.IDictionary]) {
            $hasCounter = $Value.Contains($name)
            if ($hasCounter) { $counterValue = $Value[$name] }
        }
        else {
            $property = $Value.PSObject.Properties[$name]
            if ($null -ne $property) {
                $hasCounter = $true
                $counterValue = $property.Value
            }
        }
        if (-not $hasCounter -or $null -eq $counterValue) {
            throw "Missing Codex usage counter: $name"
        }

        $number = 0L
        if (-not [long]::TryParse([string]$counterValue, [ref]$number) -or $number -lt 0) {
            throw "Invalid Codex usage counter: $name"
        }
        $counters[$name] = $number
    }
    return $counters
}

function Get-CodexUsageBaseline {
    param(
        [Parameter(Mandatory = $true)]
        [string] $TranscriptPath,
        [switch] $RequireUsage,
        [ValidateRange(0, [long]::MaxValue)]
        [long] $AfterByteOffset = 0
    )

    if (-not (Test-Path -LiteralPath $TranscriptPath -PathType Leaf)) {
        throw "Codex transcript does not exist: $TranscriptPath"
    }

    $latest = $null
    $stream = [System.IO.File]::Open((Resolve-Path -LiteralPath $TranscriptPath).Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
    $reader = $null
    try {
        if ($AfterByteOffset -gt $stream.Length) { throw 'Codex transcript byte offset exceeds file length' }
        $null = $stream.Seek($AfterByteOffset, [System.IO.SeekOrigin]::Begin)
        $reader = [System.IO.StreamReader]::new($stream, [System.Text.UTF8Encoding]::new($false, $true), ($AfterByteOffset -eq 0))
        while ($null -ne ($line = $reader.ReadLine())) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            throw 'Invalid Codex transcript: blank JSONL line'
        }
        try {
            $event = ConvertFrom-Json -InputObject $line -ErrorAction Stop
        }
        catch {
            throw "Invalid Codex transcript JSON: $($_.Exception.Message)"
        }

        if ($event.type -eq 'event_msg' -and $event.payload.type -eq 'token_count' -and
            $null -ne $event.payload.info -and $null -ne $event.payload.info.total_token_usage) {
            $latest = ConvertTo-CodexUsageCounters -Value $event.payload.info.total_token_usage
        }
        }
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        $stream.Dispose()
    }

    if ($null -eq $latest) {
        if ($RequireUsage) { throw "No Codex token_count usage observed after byte offset $AfterByteOffset" }
        return [ordered]@{
            input_tokens = 0L
            cached_input_tokens = 0L
            output_tokens = 0L
            reasoning_output_tokens = 0L
            total_tokens = 0L
        }
    }
    return $latest
}

function Get-CodexUsageDelta {
    param(
        [Parameter(Mandatory = $true)]
        [object] $Baseline,
        [Parameter(Mandatory = $true)]
        [object] $Current
    )

    $before = ConvertTo-CodexUsageCounters -Value $Baseline
    $after = ConvertTo-CodexUsageCounters -Value $Current
    foreach ($name in $before.Keys) {
        if ($after[$name] -lt $before[$name]) {
            throw "Codex usage counter regressed: $name"
        }
    }

    $inputDelta = $after.input_tokens - $before.input_tokens
    $cachedDelta = $after.cached_input_tokens - $before.cached_input_tokens
    $outputDelta = $after.output_tokens - $before.output_tokens
    $reasoningDelta = $after.reasoning_output_tokens - $before.reasoning_output_tokens
    return [ordered]@{
        in = $inputDelta
        cached = $cachedDelta
        out = $outputDelta
        reasoning = $reasoningDelta
        total = $inputDelta + $outputDelta
    }
}
