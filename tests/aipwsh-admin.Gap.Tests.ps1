#requires -Version 7.0

Describe 'aipwsh-admin parameter contract' {
  BeforeAll {
    $path = Join-Path $PSScriptRoot '..\bin\aipwsh-admin.ps1'
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw "Could not parse bin/aipwsh-admin.ps1." }
    $paramText = $ast.ParamBlock.Extent.Text
    if (-not $paramText) { throw 'The script parameter block was not found.' }
    $script:bindParameters = [scriptblock]::Create(
      "$paramText`n[pscustomobject]@{ LaunchB64 = `$LaunchB64; PanelSize = `$PanelSize }"
    )
  }

  It 'binds a plain LaunchB64 and PanelSize value' {
    $result = & $script:bindParameters -LaunchB64 'encoded-value' -PanelSize 12.5

    $result.LaunchB64 | Should -Be 'encoded-value'
    $result.PanelSize | Should -Be 12.5
  }

  It 'uses the code-defined values for empty input' {
    $result = & $script:bindParameters

    $result.LaunchB64 | Should -BeNullOrEmpty
    $result.PanelSize | Should -Be 0
  }

  It 'accepts the upper boundary of the declared double type' {
    $result = & $script:bindParameters -PanelSize ([double]::MaxValue)

    $result.PanelSize | Should -Be ([double]::MaxValue)
  }

  It 'rejects a non-numeric PanelSize with a parameter-binding message' {
    $errorRecord = $null
    try {
      & $script:bindParameters -PanelSize 'not-a-number' -ErrorAction Stop
    }
    catch {
      $errorRecord = $_
    }

    $errorRecord | Should -Not -BeNullOrEmpty
    $errorRecord.Exception.Message | Should -Match 'PanelSize'
    $errorRecord.Exception.Message | Should -Match 'cannot convert'
  }
}
