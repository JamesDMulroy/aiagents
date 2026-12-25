# Keep fixed instructions at the prompt start so providers can reuse cached prefixes.
# Put task-specific values after the fixed prefix to preserve that shared start.
function New-PiecePrompt {
    param([string]$Dir, [string[]]$Files, [string]$Check, [string]$ExecutionProse, [string]$Brief)

    $fixed = @'
You are a worker doing ONE small, fully specified piece. Rules:
- Work only in the work folder named below. You may create or edit ONLY the files listed below.
- Do not explore or search the rest of the repository. Read another file only if the brief names it.
- Use explicit interpreters for scripts (for example, `pwsh -NoProfile -NonInteractive -File script.ps1` or `python.exe script.py`). Never execute a bare script or data path, or rely on a shell association.
- Task-owned gitignored `.tmp` request and log files are permitted as test execution support only; they do not expand the exact source file scope above.
- Do not edit tests unless the test is explicitly listed in the files above. Do not weaken or skip tests.
- Do not run builds, installs, deploys, servers, git commit/push/merge, or anything except the check below.
- Never open a visible window. Never stop a process you did not start.
- The gate runs the check named below after you return. Do not launch the check yourself. Finish your scoped edits and return; on recorded check failure, repair only your assigned files in the resumed piece. Do not weaken or skip the test.
- If the piece cannot be done within these files, stop and say exactly what is missing. Do not widen the scope.
- Finish with at most 3 lines: what you changed and the check result.
'@
    $fileLines = ($Files | ForEach-Object { "  - $_" }) -join "`n"
    $prose = if ($ExecutionProse) { $ExecutionProse.Trim() } else { '' }
    $checkLine = if ($Check) { "Check: $Check" } else { 'Check: none (prose piece: write it and stop).' }
    $task = @"
THIS PIECE:
Work folder: $Dir
Files:
$fileLines
$checkLine

$($Brief.Trim())
"@
    # Here-strings keep the checkout's line endings; emit LF only so the prompt (and its cached prefix) is the same on every machine.
    return ((($fixed.TrimEnd() + "`n" + $prose + "`n" + $task) -replace "`r`n", "`n").TrimEnd() + "`n")
}
