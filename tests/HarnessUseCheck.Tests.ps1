BeforeAll {
  $scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin/harness-use-check.ps1'

  function New-SyntheticLedger {
    param(
      [Parameter(Mandatory)] [string] $Name,
      [string[]] $Lines = @()
    )

    $path = Join-Path $TestDrive $Name
    $text = if ($Lines.Count -gt 0) {
      ($Lines -join "`n") + "`n"
    } else {
      ''
    }
    [System.IO.File]::WriteAllText(
      $path,
      $text,
      [System.Text.UTF8Encoding]::new($false)
    )
    $path
  }

  function Invoke-SyntheticHarnessUseCheck {
    param(
      [Parameter(Mandatory)] [string] $Ledger,
      [int] $Hours = 4,
      [string[]] $Expect = @()
    )

    $pwshPath = (Get-Command pwsh).Source
    $arguments = @(
      '-NoProfile'
      '-File'
      $scriptPath
      '-Ledger'
      $Ledger
      '-Hours'
      ([string] $Hours)
    )
    if ($Expect.Count -gt 0) {
      $arguments += @('-Expect', ($Expect -join ','))
    }

    $output = & $pwshPath @arguments 2>&1
    [pscustomobject]@{
      Output = @($output | ForEach-Object { [string] $_ })
      Code = $LASTEXITCODE
    }
  }
}

Describe 'harness-use-check ledger mode' {
  It 'accepts the typed command entry and defaults Hours to 4' {
    $now = [datetimeoffset]::UtcNow
    $ledger = New-SyntheticLedger -Name 'typed.jsonl' -Lines @(
      ('{{"to":"alpha","timestamp":"{0}"}}' -f $now.AddHours(-1).ToString('o'))
      ('{{"to":"alpha","timestamp":"{0}"}}' -f $now.AddHours(-5).ToString('o'))
    )

    $result = Invoke-SyntheticHarnessUseCheck -Ledger $ledger -Expect @('alpha')

    $result.Code | Should -Be 0
    $result.Output | Should -Contain 'alpha: 1'
    $result.Output | Should -Not -Contain 'UNUSED: alpha'
  }

  It 'counts only qualifying pieces and groups them by the to worker' {
    $now = [datetimeoffset]::UtcNow
    $ledger = New-SyntheticLedger -Name 'window.jsonl' -Lines @(
      ('{{"to":"alpha","timestamp":"{0}"}}' -f $now.AddHours(-1).ToString('o'))
      ('{{"to":"alpha","timestamp":"{0}"}}' -f $now.AddHours(-5).ToString('o'))
      ('{{"to":"beta","timestamp":"{0}"}}' -f $now.AddHours(-2).ToString('o'))
      ('{{"to":"outside","timestamp":"{0}"}}' -f $now.AddHours(-1).ToString('o'))
    )

    $result = Invoke-SyntheticHarnessUseCheck -Ledger $ledger -Hours 4 -Expect @('alpha', 'beta', 'gamma')

    $result.Code | Should -Be 0
    $result.Output | Should -Contain 'alpha: 1'
    $result.Output | Should -Contain 'beta: 1'
    $result.Output | Should -Contain 'gamma: 0'
    $result.Output | Should -Contain 'UNUSED: gamma'
  }

  It 'handles an empty ledger and reports expected workers as unused' {
    $ledger = New-SyntheticLedger -Name 'empty.jsonl'

    $result = Invoke-SyntheticHarnessUseCheck -Ledger $ledger -Expect @('alpha', 'beta')

    $result.Code | Should -Be 0
    $result.Output | Should -Contain 'alpha: 0'
    $result.Output | Should -Contain 'beta: 0'
    $result.Output | Should -Contain 'UNUSED: alpha'
    $result.Output | Should -Contain 'UNUSED: beta'
  }

  It 'prints one line per used worker and no UNUSED line when all are used' {
    $now = [datetimeoffset]::UtcNow
    $ledger = New-SyntheticLedger -Name 'all-used.jsonl' -Lines @(
      ('{{"to":"alpha","timestamp":"{0}"}}' -f $now.AddHours(-1).ToString('o'))
      ('{{"to":"beta","timestamp":"{0}"}}' -f $now.AddHours(-1).ToString('o'))
    )

    $result = Invoke-SyntheticHarnessUseCheck -Ledger $ledger -Expect @('alpha', 'beta')

    $result.Code | Should -Be 0
    @($result.Output | Where-Object { $_ -match '^(alpha|beta): ' }) | Should -HaveCount 2
    $result.Output | Should -Not -Contain 'UNUSED: alpha'
    $result.Output | Should -Not -Contain 'UNUSED: beta'
  }
}
