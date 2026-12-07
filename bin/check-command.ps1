function Assert-CheckCommandSafe([string] $Command) {
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Command, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count) {
        throw "Check command has a PowerShell parse error: $($parseErrors[0].Message)"
    }

    $executableExtensions = @('.exe', '.com', '.bat', '.cmd')
    $interpreters = @('pwsh', 'pwsh.exe', 'powershell', 'powershell.exe', 'python', 'python.exe', 'python3', 'python3.exe', 'node', 'node.exe', 'ruby', 'ruby.exe', 'perl', 'perl.exe', 'bash', 'bash.exe', 'sh', 'sh.exe')
    $readCommands = @('get-content', 'gc', 'cat', 'type', 'read-alltext', 'convertfrom-json', 'select-string')

    foreach ($commandAst in $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $elements = @($commandAst.CommandElements)
        if (-not $elements.Count) { continue }

        $targetNode = $elements[0]
        if ($targetNode -is [System.Management.Automation.Language.StringConstantExpressionAst]) {
            $target = $targetNode.Value
        } elseif ($targetNode -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and $targetNode.NestedExpressions.Count -eq 0) {
            $target = $targetNode.Value
        } else {
            throw 'Refusing an unresolved dynamic command target; use an explicit executable or interpreter command.'
        }

        $leaf = [System.IO.Path]::GetFileName($target.Trim('"', "'"))
        $extension = [System.IO.Path]::GetExtension($leaf).ToLowerInvariant()
        if ($extension -and $extension -notin $executableExtensions) {
            throw "Refusing to launch '$target' by path. Use an explicit interpreter (for example, pwsh -File, python, or node) or a read command for data files."
        }

        $normalized = $leaf.ToLowerInvariant()
        if ($normalized -in @('invoke-expression', 'iex')) {
            throw "Refusing $leaf because it evaluates a command string; invoke a named executable or interpreter directly (for example, pwsh -File, python, or node)."
        }
        if ($normalized -in @('start-process', 'saps', 'start', 'invoke-item', 'ii')) {
            throw "Refusing $leaf because it can launch a script or data file through shell association; use an explicit interpreter command."
        }
        if ($normalized -in @('wt', 'wt.exe', 'explorer', 'explorer.exe', 'mshta', 'mshta.exe')) {
            throw "Refusing $leaf because it opens a window; use a hidden alternative such as pwsh -WindowStyle Hidden."
        }
        if ($normalized -in @('wscript', 'wscript.exe', 'cscript', 'cscript.exe')) {
            $hasBatchSwitch = @($elements | Select-Object -Skip 1 | ForEach-Object { if ($_ -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $_.Value } elseif ($_ -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and $_.NestedExpressions.Count -eq 0) { $_.Value } }) -contains '//B'
            if (-not $hasBatchSwitch) {
                throw "Refusing $leaf because it opens a window; use a hidden alternative such as $leaf //B."
            }
        }

        if ($normalized -in @('cmd', 'cmd.exe')) {
            $commandArguments = @($elements | Select-Object -Skip 1 | ForEach-Object { if ($_ -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $_.Value } else { '' } })
            for ($i = 0; $i -lt $commandArguments.Count; $i++) {
                if ($commandArguments[$i] -ieq '/c' -or $commandArguments[$i] -ieq '/k') {
                    $dispatch = if ($i + 1 -lt $commandArguments.Count) { $commandArguments[$i + 1] } else { '' }
                    $dispatchLeaf = [System.IO.Path]::GetFileName($dispatch.Trim('"', "'"))
                    $dispatchExtension = [System.IO.Path]::GetExtension($dispatchLeaf).ToLowerInvariant()
                    $switch = $commandArguments[$i].ToLowerInvariant()
                    if ($dispatchLeaf -in @('start', 'call')) {
                        throw "Refusing cmd.exe $switch $dispatchLeaf shell-association dispatch; invoke the target with an explicit interpreter (for example, pwsh -File, python, or node)."
                    }
                    if ($dispatchExtension -and $dispatchExtension -notin $executableExtensions) {
                        throw "Refusing cmd.exe $switch shell-association dispatch of a script or data path; invoke it with an explicit interpreter."
                    }
                }
            }
        }

        if ($normalized -in $interpreters -or $normalized -in $readCommands) { continue }
    }
}
