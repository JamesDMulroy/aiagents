# jimmy-reference.ps1 - jimmy cannot open files. This gives the text of the project files a brief names
# ("Read bin/x.ps1 first"), so the gate can put them in the prompt. Dot-sourced by piece.ps1.
function Get-JimmyReference {
    param(
        [Parameter(Mandatory = $true)][string] $Dir,
        [string] $Brief = '',
        [string[]] $Skip = @(),          # the file to write and the files of the check
        [int] $MaxChars = 12000          # all reference text together; more than this is a piece for a larger worker
    )
    $root = [IO.Path]::GetFullPath($Dir).TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $given = @{}
    $parts = @()
    $total = 0
    foreach ($match in [regex]::Matches($Brief, '(?<![\w./\\-])[\w.-]+(?:/[\w.-]+)+\.[A-Za-z0-9]+')) {
        $relative = $match.Value
        if ($given.ContainsKey($relative) -or $Skip -contains $relative) { continue }
        $given[$relative] = $true
        $full = [IO.Path]::GetFullPath((Join-Path $Dir $relative))
        if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        $text = [string](Get-Content -LiteralPath $full -Raw)
        $total += $text.Length
        if ($total -gt $MaxChars) { throw "the brief names $relative and the reference text is $total chars; jimmy cannot open files and takes at most $MaxChars." }
        $parts += "Contents of $relative (reference only; do not return it):`n$text"
    }
    $parts -join "`n`n"
}
