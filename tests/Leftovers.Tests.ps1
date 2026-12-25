Describe 'leftovers report' {
    BeforeAll {
        $script:work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        $script:state = Join-Path $script:work 'state'
        $script:slots = Join-Path $script:work 'slots'
        $script:temps = Join-Path $script:work 'temps'
        $script:report = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin/leftovers.ps1'
        $script:pwshExe = (Get-Command pwsh).Source
        foreach ($dir in @('remote-gate/m1/k1','remote-gate/m1/k2','remote-gate/m2/k3')) {
            New-Item -ItemType Directory -Path (Join-Path $script:state $dir) -Force | Out-Null
        }
        foreach ($dir in @('in/a','in/b','tree1','tree2','tree3')) {
            New-Item -ItemType Directory -Path (Join-Path $script:slots $dir) -Force | Out-Null
        }
        foreach ($entry in @('aia-1','aia-2','other')) {
            New-Item -ItemType Directory -Path (Join-Path $script:temps $entry) | Out-Null
        }
    }
    AfterAll { Remove-Item -LiteralPath $script:work -Recurse -Force }
    It 'prints exact counts and uses the computer name by default' {
        $out = & $script:pwshExe -NoProfile -File $script:report -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 40 -Name pc1 2>$null
        $LASTEXITCODE | Should -Be 0
        $out | Should -Be 'machine=pc1 disk=40% gate_jobs=3 slot_jobs=2 slot_trees=3 tmp_aia=2'
        $out = & $script:pwshExe -NoProfile -File $script:report -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 40 2>$null
        $LASTEXITCODE | Should -Be 0
        $out | Should -Be "machine=$env:COMPUTERNAME disk=40% gate_jobs=3 slot_jobs=2 slot_trees=3 tmp_aia=2"
    }
    It 'uses the configured alert threshold and returns its status' {
        $env:AIA_DISK_ALERT = $null
        & $script:pwshExe -NoProfile -File $script:report -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 85 *> $null
        $LASTEXITCODE | Should -Be 1
        & $script:pwshExe -NoProfile -File $script:report -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 85 -Alert 90 *> $null
        $LASTEXITCODE | Should -Be 0
        $env:AIA_DISK_ALERT = '90'
        & $script:pwshExe -NoProfile -File $script:report -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 85 *> $null
        $LASTEXITCODE | Should -Be 0
        $env:AIA_DISK_ALERT = $null
    }
    It 'counts missing folders as zero without creating anything' {
        $before = (Get-ChildItem $script:work -Recurse -Force | ForEach-Object FullName | Sort-Object) -join "`n"
        & $script:pwshExe -NoProfile -File $script:report -StateDir (Join-Path $script:work 'missing-state') -SlotRoot (Join-Path $script:work 'missing-slots') -TempDir (Join-Path $script:work 'missing-temp') -DiskPercent 40 *> $null
        $LASTEXITCODE | Should -Be 0
        $after = (Get-ChildItem $script:work -Recurse -Force | ForEach-Object FullName | Sort-Object) -join "`n"
        $after | Should -Be $before
    }
    It 'lists this PC and every machine reached over ssh with -All' {
        $fake = Join-Path $script:work 'fake-ssh.cmd'
        Set-Content -LiteralPath $fake -Value @(
            '@echo off'
            'echo %* | findstr /C:"sf-status" >nul && (echo disk=91%% work_entries=5 spool_kb=7 tmp_aia=1) || (echo machine=pc2 disk=30%% gate_jobs=0 slot_jobs=4 slot_trees=1 tmp_aia=0)'
        )
        $machines = [ordered]@{
            pc2 = @{ kind = 'windows'; ssh = 'pc2-host'; root = 'C:/slots' }
            srv = @{ kind = 'linux'; ssh = 'srv-host'; root = '/srv' }
            here = @{ kind = 'windows'; ssh = ''; root = 'C:/x' }
        }
        @{ thisMachine = 'here'; machines = $machines } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $script:state 'machines.json')
        $out = @(& $script:pwshExe -NoProfile -File $script:report -All -SshExe $fake -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 40 -Name pc1 2>$null)
        $LASTEXITCODE | Should -Be 1
        $out.Count | Should -Be 3
        $out[0] | Should -Be 'machine=pc1 disk=40% gate_jobs=3 slot_jobs=2 slot_trees=3 tmp_aia=2'
        $out[1] | Should -Be 'machine=pc2 disk=30% gate_jobs=0 slot_jobs=4 slot_trees=1 tmp_aia=0'
        $out[2] | Should -Be 'machine=srv disk=91% work_entries=5 spool_kb=7 tmp_aia=1'
        $out = @(& $script:pwshExe -NoProfile -File $script:report -All -SshExe (Join-Path $script:work 'no-such-ssh.cmd') -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 40 -Name pc1 2>$null)
        $LASTEXITCODE | Should -Be 0
        $out[1] | Should -Be 'machine=pc2 not reached'
        Remove-Item -LiteralPath (Join-Path $script:state 'machines.json')
    }
    It 'prints the same six values as JSON numbers and text' {
        $out = & $script:pwshExe -NoProfile -File $script:report -StateDir $script:state -SlotRoot $script:slots -TempDir $script:temps -DiskPercent 40 -Name pc1 -Json 2>$null
        $LASTEXITCODE | Should -Be 0
        $json = $out | ConvertFrom-Json
        $json.machine | Should -Be 'pc1'
        $json.disk | Should -Be 40
        $json.gate_jobs | Should -Be 3
        $json.slot_jobs | Should -Be 2
        $json.slot_trees | Should -Be 3
        $json.tmp_aia | Should -Be 2
    }
}
