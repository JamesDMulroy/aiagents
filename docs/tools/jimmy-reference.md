# jimmy-reference

## Purpose

The `Get-JimmyReference` function collects the text of project files named in a brief. It is intended to provide reference text to the piece-processing workflow because the associated worker cannot open files directly. The function is dot-sourced by `piece.ps1`; the source comment states that it supplies text for project files after a brief says to read them first.

An operator runs this helper when a brief identifies repository files that must be supplied as reference material. The function reads only matching files that exist as regular files and whose resolved paths remain below the supplied directory. It skips names already encountered and names listed in `Skip`, and it stops with an exception if the accumulated reference text exceeds `MaxChars`.

## Parameters

| name | type | default | meaning |
| --- | --- | --- | --- |
| `Dir` | `string` | none; mandatory | Root directory used to resolve the relative file names found in `Brief`. |
| `Brief` | `string` | `''` | Text searched for relative file names matching the function's regular expression. |
| `Skip` | `string[]` | `@()` | Relative file names that must not be read, in addition to names already processed. |
| `MaxChars` | `int` | `12000` | Maximum total character count for the collected reference text. |

## Exit codes and output

The function does not define or set a process exit code. The code contains no explicit success or failure exit-code values. On successful completion, it returns one string made by joining each collected item with two newline characters. Each item has the form `Contents of relative-name (reference only; do not return it):`, followed by a newline and the file text. If no eligible files are found, the joined result is an empty string.

The function throws an exception when the running character total becomes greater than `MaxChars`. The exception text is: `the brief names relative-name and the reference text is total chars; jimmy cannot open files and takes at most MaxChars.` The values in that message are the current relative name, the accumulated character count, and the configured maximum. It also skips a name when it was already given, when it is in `Skip`, when its resolved path is outside the root, or when it is not a regular file; those cases produce no output line and no explicit exit code.

## Example

```powershell
$referenceText = Get-JimmyReference -Dir '/path/to/project' -Brief 'Read bin/jimmy-reference.ps1 first' -Skip @('docs/tools/jimmy-reference.md')
```

This prints no text by itself because the function assigns its returned string to `$referenceText`. The returned value contains a `Contents of bin/jimmy-reference.ps1 (reference only; do not return it):` line, followed by the text of that file, when `bin/jimmy-reference.ps1` exists below `/path/to/project`, is not skipped, and the accumulated text does not exceed `12000` characters.
