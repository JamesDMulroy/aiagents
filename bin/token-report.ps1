[CmdletBinding()]
param(
    [string]$Since = '7d',
    [string[]]$By = @('agent,model,effort'),
    [switch]$Json,
    [string]$Ledger = (Join-Path $env:LOCALAPPDATA 'AIAgents\usage.jsonl'),
    [string]$PieceLedger = (Join-Path $env:LOCALAPPDATA 'AIAgents\pieces.jsonl')
)

$ErrorActionPreference = 'Stop'
$cutoff = if ($Since -match '^(\d+)([dh])$') { (Get-Date).ToUniversalTime().AddDays(-[double]$Matches[1] * $(if ($Matches[2] -eq 'h') { 1 / 24 } else { 1 })) } else { ([datetime]::Parse($Since)).ToUniversalTime() }
$groups = @($By | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
$validGroups = @('agent','model','effort','source','role')
if (-not $groups.Count -or @($groups | Where-Object { $_ -notin $validGroups }).Count) { throw "-By accepts: $($validGroups -join ', ')" }

function Read-Lines([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $items = @()
    foreach ($line in [IO.File]::ReadLines($Path)) {
        if (-not [string]::IsNullOrWhiteSpace($line)) { try { $items += ,($line | ConvertFrom-Json -AsHashtable) } catch { } }
    }
    return $items
}
function Get-Value($Object, [string]$Name) { if ($Object -is [System.Collections.IDictionary]) { return $Object[$Name] }; return $null }
function Get-UtcInstant($Value) {
    if ($Value -is [datetimeoffset]) { return $Value.ToUniversalTime().UtcDateTime }
    if ($Value -is [datetime]) { return $Value.ToUniversalTime() }
    if ($Value -is [string]) { return ([datetimeoffset]::Parse($Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)).UtcDateTime }
    throw 'Timestamp is not a supported date value'
}
function As-Number($Value) { if ($null -eq $Value -or "$Value" -eq '') { return $null }; try { return [double]$Value } catch { return $null } }

$rows = @()
foreach ($x in (Read-Lines $Ledger)) {
    try { $at = Get-UtcInstant (Get-Value $x 'at') } catch { continue }
    if ($at -lt $cutoff) { continue }
    $source = [string](Get-Value $x 'source')
    if (-not $source) { $source = 'usage' }
    $rows += [pscustomobject]@{ at=$at; source=$source; agent=(Get-Value $x 'agent'); model=(Get-Value $x 'model'); effort=(Get-Value $x 'effort'); role=(Get-Value $x 'role'); job=(Get-Value $x 'job'); in=(As-Number (Get-Value $x 'in')); cached=(As-Number (Get-Value $x 'cached')); out=(As-Number (Get-Value $x 'out')); reasoning=(As-Number (Get-Value $x 'reasoning')); total=(As-Number (Get-Value $x 'total')); secs=(As-Number (Get-Value $x 'secs')); result=(Get-Value $x 'result') }
}
$pieceRows = @()
foreach ($x in (Read-Lines $PieceLedger)) {
    try { $at = Get-UtcInstant (Get-Value $x 'at') } catch { continue }
    if ($at -lt $cutoff) { continue }
    $job = Get-Value $x 'session'; if (-not $job) { $job = Get-Value $x 'job' }
    $pieceRows += [pscustomobject]@{ at=$at; source='piece'; agent=(Get-Value $x 'to'); model=(Get-Value $x 'model'); effort=(Get-Value $x 'effort'); role='piece'; job=$job; in=$null; cached=$null; out=$null; reasoning=$null; total=(As-Number (Get-Value $x 'tokens')); secs=(As-Number (Get-Value $x 'secs')); result=(Get-Value $x 'result') }
}
$usagePieceKeys = @{}; foreach ($r in $rows) { if ($r.source -eq 'piece' -and $r.job) { $usagePieceKeys[[string]$r.job] = $true } }
foreach ($r in $pieceRows) { if (-not $r.job -or -not $usagePieceKeys.ContainsKey([string]$r.job)) { $rows += $r } }

$resultRows = @(); $allKeys = @($groups + @('ALL') | Select-Object -Unique)
$sets = @()
if ($rows.Count) {
    $sets += ,@{ name='ALL'; items=@($rows) }
    foreach ($g in $groups) { }
    $grouped = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $keys = [Collections.Generic.List[string]]::new()
    foreach ($row in $rows) {
        $labels = @($groups | ForEach-Object {
            $v = $row.$_
            if ($null -eq $v -or [string]$v -eq '') { $null } else { [string]$v }
        })
        # Use structured JSON as the key, never a delimiter used for display.
        $key = ConvertTo-Json -InputObject $labels -Compress
        if (-not $grouped.ContainsKey($key)) {
            $grouped[$key] = @{ name='GROUP'; labels=$labels; items=[Collections.Generic.List[object]]::new() }
            $keys.Add($key)
        }
        $grouped[$key].items.Add($row)
    }
    foreach ($key in $keys) { $sets += ,$grouped[$key] }
}
foreach ($set in $sets) {
    $items = @($set.items | ForEach-Object { $_ }); $n=$items.Count; $judged=@($items | Where-Object { $null -ne $_.result }); $judgedCount=$judged.Count; $passed=@($judged | Where-Object { $_.result -eq 'pass' }).Count
    $sum = { param($field) $known=@($items | ForEach-Object { $_.$field } | Where-Object { $null -ne $_ }); if ($known.Count) { [double](($known | Measure-Object -Sum).Sum) } else { $null } }
    $judgedSum = { param($field) $known=@($judged | ForEach-Object { $_.$field } | Where-Object { $null -ne $_ }); if ($known.Count) { [double](($known | Measure-Object -Sum).Sum) } else { $null } }
    $tin=&$sum 'in'; $cache=&$sum 'cached'; $tout=&$sum 'out'; $reason=&$sum 'reasoning'; $total=&$sum 'total'
    $secsList=@($items | ForEach-Object { $_.secs } | Where-Object { $null -ne $_ }); $med=$null; if ($items.Count) { $knownTotals=@($items | ForEach-Object { $_.total } | Where-Object { $null -ne $_ } | Sort-Object); if ($knownTotals.Count) { $m=[math]::Floor($knownTotals.Count/2); $med=if ($knownTotals.Count % 2) { $knownTotals[$m] } else { ($knownTotals[$m-1]+$knownTotals[$m])/2 } } }
    $props=[ordered]@{}
    if ($set.name -eq 'ALL') { foreach($g in $groups){$props[$g]='ALL'} }
    else {
        for($i=0;$i -lt $groups.Count;$i++){
            $label=$set.labels[$i]
            $props[$groups[$i]]=if ($null -eq $label) { '-' } else { $label }
        }
    }
    $judgedTotal=&$judgedSum 'total'; $props.runs=$n; $props.passed=$(if($judgedCount){$passed}else{$null}); $props.pass_pct=$(if($judgedCount){[math]::Round(100*$passed/$judgedCount,1)}else{$null}); $props.total=$total; $props.in=$tin; $props.cached=$cache
    $props.cache_pct=$(if($null -ne $tin -and $tin -ne 0 -and $null -ne $cache){[math]::Round(100*$cache/$tin,1)}else{$null}); $props.out=$tout; $props.reasoning=$reason
    $props.out_in_ratio=$(if($null -ne $tin -and $tin -ne 0 -and $null -ne $tout){[math]::Round($tout/$tin,2)}else{$null}); $props.median_total=$med
    $props.total_per_pass=$(if($passed -and $null -ne $judgedTotal){[math]::Round($judgedTotal/$passed,2)}else{$null}); $props.avg_secs=$(if($secsList.Count){[math]::Round(($secsList|Measure-Object -Average).Average,2)}else{$null}); $props.stopped=@($items|Where-Object{$_.result -eq 'stopped'}).Count
    $props['_all'] = ($set.name -eq 'ALL')
    $resultRows += [pscustomobject]$props
}
$resultRows = @($resultRows | Where-Object { -not $_._all } | Sort-Object @{Expression='runs';Descending=$true}) + @($resultRows | Where-Object { $_._all })
$resultRows = @($resultRows | Select-Object -Property * -ExcludeProperty _all)
if ($Json) { ConvertTo-Json -InputObject @($resultRows) -Depth 5 } else {
    $display = @($resultRows | ForEach-Object {
        $copy=[ordered]@{}; foreach($g in $groups){$v=if($null -eq $_.$g){'-'}else{[string]$_.$g}; if($v.Length -gt 22){$v=$v.Substring(0,21)+'…'}; $copy[$g]=$v}
        $labels=[ordered]@{runs='runs';passed='pass';pass_pct='pass%';total='total';in='in';cached='cached';cache_pct='cache%';out='out';reasoning='reason';out_in_ratio='out/in';median_total='med/run';total_per_pass='per-pass';avg_secs='secs';stopped='stopped'}
        foreach($name in $labels.Keys){$value=$_.PSObject.Properties[$name].Value; if($null -eq $value){$copy[$labels[$name]]='-'}elseif($name -in @('total','in','cached','out','reasoning','median_total','total_per_pass')){$copy[$labels[$name]]=('{0:N0}' -f $value)}elseif($name -in @('pass_pct','cache_pct')){$copy[$labels[$name]]=('{0:N1}' -f $value)}elseif($name -eq 'out_in_ratio'){$copy[$labels[$name]]=('{0:N2}' -f $value)}else{$copy[$labels[$name]]=$value}}
        [pscustomobject]$copy
    })
    $display | Format-Table -AutoSize | Out-String -Width 240 | Write-Output
}
