BeforeAll {
  $scriptPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'bin/harness-use-check.ps1'

  function Invoke-SyntheticHarnessUseCheck {
    param(
      [string[]] $ScriptArguments = @()
    )

    $pwshPath = (Get-Command pwsh).Source
    $arguments = @('-NoProfile', '-File', $scriptPath) + $ScriptArguments
    $output = & $pwshPath @arguments 2>&1
    [pscustomobject]@{
      Output = @($output | ForEach-Object { [string] $_ })
      Code = $LASTEXITCODE
    }
  }
}

Describe 'harness-use-check settings and ledger time' {
  BeforeEach {
    $ledger = Join-Path $TestDrive 'pieces.jsonl'
    $now = [datetime]::UtcNow.ToString('o')
    $lines = @(
      ('{{"to":"cj","at":"{0}"}}' -f $now)
      ('{{"to":"jimmy","at":"{0}"}}' -f $now)
    )
    [System.IO.File]::WriteAllText(
      $ledger,
      ($lines -join "`n") + "`n",
      [System.Text.UTF8Encoding]::new($false)
    )
    $settings = Join-Path $TestDrive 'settings.json'
    $config = @{
      ledger = $ledger
      hours = 4
      expect = @('cj', 'jimmy', 'cf')
    } | ConvertTo-Json
    [System.IO.File]::WriteAllText(
      $settings,
      $config,
      [System.Text.UTF8Encoding]::new($false)
    )
  }

  It 'counts ledger rows using the at field' {
    $result = Invoke-SyntheticHarnessUseCheck -ScriptArguments @('-Ledger', $ledger, '-Expect', 'cj,jimmy,cf')

    $result.Code | Should -Be 0
    $result.Output | Should -Contain 'cj: 1'
    $result.Output | Should -Contain 'jimmy: 1'
    $result.Output | Should -Not -Contain 'UNUSED: cj'
    $result.Output | Should -Not -Contain 'UNUSED: jimmy'
    $result.Output | Should -Contain 'cf: 0'
    $result.Output | Should -Contain 'UNUSED: cf'
  }

  It 'loads ledger hours and expected workers from a settings file' {
    $result = Invoke-SyntheticHarnessUseCheck -ScriptArguments @('-ConfigPath', $settings)

    $result.Code | Should -Be 0
    $result.Output | Should -Contain 'cj: 1'
    $result.Output | Should -Contain 'jimmy: 1'
    $result.Output | Should -Not -Contain 'UNUSED: cj'
    $result.Output | Should -Not -Contain 'UNUSED: jimmy'
    $result.Output | Should -Contain 'cf: 0'
    $result.Output | Should -Contain 'UNUSED: cf'
  }

  It 'uses command line expected workers over settings' {
    $result = Invoke-SyntheticHarnessUseCheck -ScriptArguments @('-ConfigPath', $settings, '-Expect', 'cj')

    $result.Code | Should -Be 0
    $result.Output | Should -Contain 'cj: 1'
    $result.Output | Should -Not -Contain 'UNUSED: cj'
    $result.Output | Should -Not -Contain 'UNUSED: cf'
    $result.Output | Should -Not -Contain 'cf: 0'
  }

  It 'rejects a settings file containing invalid JSON' {
    [System.IO.File]::WriteAllText(
      $settings,
      'not json',
      [System.Text.UTF8Encoding]::new($false)
    )

    $result = Invoke-SyntheticHarnessUseCheck -ScriptArguments @('-ConfigPath', $settings)

    $result.Code | Should -Be 2
    $result.Output | Should -Contain 'ConfigPath must contain valid JSON'
  }
}
