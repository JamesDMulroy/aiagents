# doc-check.ps1

## Purpose

This script checks whether a documentation file exists and contains enough text
and section headings to meet the configured minimums. Run it when a document
needs a simple content-thickness check based on character count and headings
that begin with `## `. The script reads the file named by `-Path` as raw text,
counts all characters in that text, and counts matching section-heading lines.
Without `-OperatorPage`, this is a length and heading-count check, not a
semantic review or a general Markdown validator. The input path
must identify an existing filesystem leaf. If the path does not identify such a
file, the script reports that the document is missing and returns exit code 2.

When the file exists, the script compares its character count with `-MinChars`
and its matching section count with `-MinSections`. The check succeeds only
when both counts are greater than or equal to their corresponding minimums.
This makes the command useful as a lightweight gate after creating or editing
documentation, especially when the expected minimum size and number of level-
two sections are known. The script uses the supplied values for the current
invocation; it does not write to the document or modify other files.

After both minimums pass, `-OperatorPage` also checks for a first-line title
matching the filename with an optional .ps1 suffix; the four expected level-two
headings in order; no level-three headings outside fenced code; and a
four-column parameter table. It expects the Example section to name the script
and flags machine-specific Windows Work or Users paths. It compares documented
parameter names with the PowerShell AST when the target script exists, parses
without errors and has a parameter block. It does not run the target script.

## Parameters

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `Path` | `string` | Mandatory; no default | The path passed to `Test-Path` and `Get-Content`; it must identify an existing leaf file. |
| `MinChars` | `int` | `1500` | The minimum number of characters required in the file content. |
| `MinSections` | `int` | `3` | The minimum number of lines matching the regular expression `(?m)^## `, meaning lines that begin with `## `. |
| `OperatorPage` | `switch` | Off | Also validate the operator-page structure after the size checks pass. |
| `Script` | `string` | In operator mode, infer the corresponding script in bin if omitted. | Choose the script whose AST parameter names should match the table; no effect in basic mode. |

`Path` is declared mandatory, while `MinChars` and `MinSections` are optional.
The parameter declarations do not define validation ranges, so the script
receives integer values for the two thresholds without adding another visible
validation step. The defaults apply when those optional parameters are omitted.
The section count is based only on the regular-expression matches shown above;
other heading forms are not included in that count.

## Exit codes and output

If the path does not identify an existing leaf, the script writes `doc missing`
and exits with code `2`.

If both measured values meet their thresholds and any requested operator checks
pass, the script
writes `doc ok: <character count> chars, <section count> sections` and exits
with code `0`. The displayed character count is the value of the content's
`Length`, and the displayed section count is the number of matches for the
script's `(?m)^## ` expression.

If the file exists but either measured value is below its threshold, the script
writes `doc too thin: <character count> chars, <section count> sections` and
exits with code `1`. This can be followed by advice on the character shortfall
or the shortest sections. Operator-page violations also exit with code 1 and
print specific diagnostic lines instead of a success message.

## Example

```powershell
pwsh -NoProfile -File bin/doc-check.ps1 -Path docs/tools/doc-check.md -OperatorPage -Script bin/doc-check.ps1
```
