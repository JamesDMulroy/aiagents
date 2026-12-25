#requires -Version 7.0
BeforeAll {
    $script:Repo = Split-Path -Parent $PSScriptRoot
    $script:Tool = Join-Path $script:Repo 'bin\queue.ps1'
    $script:Pwsh = [Environment]::ProcessPath
    $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("aiagents-queue-pack-encoding-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
    $script:FakeGate = Join-Path $script:Root 'fake-gate.ps1'
    'exit 0' | Set-Content -LiteralPath $script:FakeGate
    $script:LocalAppData = Join-Path $script:Root 'localappdata'
    New-Item -ItemType Directory -Force -Path (Join-Path $script:LocalAppData 'AIAgents') | Out-Null
    $routing = [ordered]@{
        workers = [ordered]@{ w = 'w' }
        levels = [ordered]@{ '1' = [ordered]@{ what = 'logic'; effort = 'medium'; ladder = @() } }
        level1Files = '\.(md|txt)$'
        noSecurityWork = @()
        securityNames = '(?i)(auth|login|passw|secret|token)'
        qc = [ordered]@{ to = @(); model = ''; effort = 'low'; rules = @() }
    }
    $routing | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $script:LocalAppData 'AIAgents\routing.json') -Encoding utf8NoBOM
    # Text outside ASCII, built from code points so this file itself stays ASCII.
    $script:Marker = 'caf' + [char]0x00E9 + ' ' + [char]0x2014 + ' ' + [char]0x6F22 + [char]0x5B57
    function Invoke-Q([string]$Q, [string[]]$QueueValues) {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $script:LocalAppData
            $out = & $script:Pwsh -NoProfile -NonInteractive -File $script:Tool @QueueValues -Queue $Q -Gate $script:FakeGate 2>&1
            $code = $LASTEXITCODE
        } finally { $env:LOCALAPPDATA = $saved }
        [pscustomobject]@{ Code = $code; Text = ($out | Out-String) }
    }
    # Runs the pack the way the acceptance step does: hidden child process, standard output taken as raw bytes.
    function Get-PackBytes([string]$Q, [string]$Id) {
        $startInfo = [System.Diagnostics.ProcessStartInfo]::new()
        $startInfo.FileName = $script:Pwsh
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $startInfo.Environment['LOCALAPPDATA'] = $script:LocalAppData
        foreach ($value in @('-NoProfile', '-NonInteractive', '-File', $script:Tool, 'pack', '-Full', '-Queue', $Q, '-Id', $Id, '-PackState', 'done')) { [void]$startInfo.ArgumentList.Add($value) }
        $process = [System.Diagnostics.Process]::new()
        $process.StartInfo = $startInfo
        [void]$process.Start()
        try {
            $errorTask = $process.StandardError.ReadToEndAsync()
            $buffer = [IO.MemoryStream]::new()
            $process.StandardOutput.BaseStream.CopyTo($buffer)
            $process.WaitForExit()
            [pscustomobject]@{ Code = $process.ExitCode; Bytes = $buffer.ToArray(); Stderr = $errorTask.Result }
        } finally { $process.Dispose() }
    }
    function New-DonePiece([string]$Id) {
        $q = Join-Path $script:Root ([guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Force $q | Out-Null
        $brief = Join-Path $q "$Id.md"
        [IO.File]::WriteAllText($brief, "Brief line: $script:Marker`n", [Text.UTF8Encoding]::new($false))
        [IO.File]::WriteAllText((Join-Path $q 'a.py'), "# file line: $script:Marker`n", [Text.UTF8Encoding]::new($false))
        $added = Invoke-Q $q @('add', '-Id', $Id, '-To', 'w', '-Model', 'm', '-Dir', $q, '-Files', 'a.py', '-Check', 'exit 0', '-BriefFile', $brief, '-ItemId', 'T1')
        $added.Code | Should -Be 0
        Invoke-Q $q @('work', '-Slot', 'pack-slot') | Out-Null
        Test-Path -LiteralPath (Join-Path $q "done\$Id.json") | Should -BeTrue
        $q
    }
}
AfterAll {
    Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
}

Describe 'queue pack output encoding' {
    It 'writes strict UTF-8 when the evidence has characters outside ASCII' {
        $q = New-DonePiece 'pack-utf8'
        $result = Get-PackBytes $q 'pack-utf8'
        $result.Code | Should -Be 0
        $result.Stderr | Should -BeNullOrEmpty
        $strict = [Text.UTF8Encoding]::new($false, $true)
        { $strict.GetString($result.Bytes) } | Should -Not -Throw
    }

    It 'keeps the characters themselves, not question marks' {
        $q = New-DonePiece 'pack-chars'
        $result = Get-PackBytes $q 'pack-chars'
        $text = [Text.UTF8Encoding]::new($false, $true).GetString($result.Bytes)
        $text.Contains("Brief line: $script:Marker") | Should -BeTrue
        $text.Contains("# file line: $script:Marker") | Should -BeTrue
    }

    It 'gives the same bytes on a second run' {
        $q = New-DonePiece 'pack-stable'
        $first = Get-PackBytes $q 'pack-stable'
        $second = Get-PackBytes $q 'pack-stable'
        [Convert]::ToHexString($second.Bytes) | Should -Be ([Convert]::ToHexString($first.Bytes))
    }
}
