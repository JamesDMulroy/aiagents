#requires -Version 7.0

Describe 'repository lease functions' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot '..\bin\repository-lease.ps1'
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$errors)
        foreach ($functionName in 'Enter-RepositoryLease', 'Exit-RepositoryLease') {
            $functionAst = $ast.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $functionName }, $true)
            if (-not $functionAst) { throw "$functionName was not found in bin/repository-lease.ps1." }
            . ([scriptblock]::Create($functionAst.Extent.Text))
        }
        $script:leaseFolder = Join-Path $PSScriptRoot '..\.tmp\repository-lease-gap'
        New-Item -ItemType Directory -Path $script:leaseFolder -Force | Out-Null
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:leaseFolder) {
            Remove-Item -LiteralPath $script:leaseFolder -Recurse -Force
        }
    }

    It 'acquires and releases a plain lease file' {
        $leasePath = Join-Path $script:leaseFolder 'plain.lock'
        $lease = Enter-RepositoryLease -Path $leasePath

        try {
            $lease | Should -BeOfType ([System.IO.FileStream])
            Test-Path -LiteralPath $leasePath | Should -BeTrue
        }
        finally {
            Exit-RepositoryLease -Lease $lease
        }

        $lease.SafeFileHandle.IsClosed | Should -BeTrue
    }

    It 'rejects an empty lease path' {
        { Enter-RepositoryLease -Path '' } | Should -Throw '*empty string*'
    }

    It 'locks the first byte of a one-byte lease file' {
        $leasePath = Join-Path $script:leaseFolder 'boundary.lock'
        [System.IO.File]::WriteAllBytes($leasePath, [byte[]](0))
        $lease = Enter-RepositoryLease -Path $leasePath

        try {
            $lease.Length | Should -Be 1
        }
        finally {
            Exit-RepositoryLease -Lease $lease
        }
    }

    It 'reports a missing parent directory' {
        $leasePath = Join-Path $script:leaseFolder 'missing-parent\lease.lock'

        { Enter-RepositoryLease -Path $leasePath } | Should -Throw '*Could not find a part of the path*'
    }
}
