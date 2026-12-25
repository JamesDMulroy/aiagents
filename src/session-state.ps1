function Get-AiSessionState {
    param([int]$TabPid = 0)
    $latest = @{}
    $liveTabs = @{}
    $dir = Join-Path $env:LOCALAPPDATA 'AIAgents\sessions'
    foreach ($file in Get-ChildItem -LiteralPath $dir -Filter '*.json' -ErrorAction SilentlyContinue) {
        try {
            $s = Get-Content -LiteralPath $file.FullName -Raw | ConvertFrom-Json
            $owner = [int]$s.TabPid
            if ($owner -le 0 -or ($TabPid -gt 0 -and $owner -ne $TabPid)) { continue }
            if ($TabPid -gt 0 -and $env:AIAGENTS_INSTANCE -and $s.Instance -ne $env:AIAGENTS_INSTANCE) { continue }
            if (-not $liveTabs.ContainsKey($owner)) { $liveTabs[$owner] = Get-Process -Id $owner -ErrorAction SilentlyContinue }
            $process = $liveTabs[$owner]
            if (-not $process -or [datetime]$s.At -lt $process.StartTime) { continue }
            if (-not $latest.ContainsKey($s.Id) -or [datetime]$s.At -gt [datetime]$latest[$s.Id].At) { $latest[$s.Id] = $s }
        } catch { }
    }
    return @($latest.Values | Where-Object { $_.State -notin @('closed','completed') } | Sort-Object At)
}
function Get-AiSessionRows {
    param([int]$TabPid, [object[]]$Sessions)
    $rows=[Collections.Generic.List[object]]::new()
    if (-not $PSBoundParameters.ContainsKey('Sessions')) { $Sessions = @(Get-AiSessionState -TabPid $TabPid) }
    $sessions = @($Sessions | Where-Object { $_.TabPid -eq $TabPid })
    $byId=@{};foreach($s in $sessions){$byId[$s.Id]=$s}
    $children=@{};$roots=[Collections.Generic.List[object]]::new()
    foreach($s in $sessions){
        if(-not $s.ParentId -or -not $byId.ContainsKey($s.ParentId) -or $s.ParentId -eq $s.Id){$roots.Add($s);continue}
        if(-not $children.ContainsKey($s.ParentId)){$children[$s.ParentId]=[Collections.Generic.List[object]]::new()}
        $children[$s.ParentId].Add($s)
    }
    $seen=@{}
    $emit={
        param($s,[int]$depth)
        if($seen.ContainsKey($s.Id)){return}
        $seen[$s.Id]=$true
        $text=('  '*$depth)+"$($s.Provider) $($s.Name) $($s.Model) [$($s.State)] $($s.Id)"
        $rows.Add(@(@{t='    '+$text;c='Cyan';SessionId=$s.Id;Depth=$depth}))
        if($children.ContainsKey($s.Id)){foreach($child in @($children[$s.Id] | Sort-Object At,Id)){& $emit $child ($depth+1)}}
    }
    foreach($root in @($roots | Sort-Object At,Id)){& $emit $root 0}
    # A malformed parent cycle has no root; show each member once rather than
    # silently losing the running session.
    foreach($s in @($sessions | Sort-Object At,Id)){& $emit $s 0}
    return ,$rows
}
