# piece-prompt.ps1

## Purpose

The `piece-prompt.ps1` script defines a PowerShell function named `New-PiecePrompt`. The function assembles and returns a worker prompt as a string. Use it when a caller needs to combine fixed worker instructions with a work folder, an exact file list, an optional check command, optional execution prose, and a brief describing one piece of work.

The returned prompt starts with fixed instructions. Those instructions describe the worker's scope, permitted file changes, explicit interpreter usage, test and process restrictions, visible-window restrictions, and the requirement to report in at most three lines. The function then appends the execution prose, when supplied, followed by a task block. The task block identifies the work folder, lists each file on its own indented line, states the check, and includes the trimmed brief.

The function preserves the order of the file array. It trims the execution prose and brief before placing them in the prompt. An empty execution-prose value produces no prose text. An empty check value produces the text `Check: none (prose piece: write it and stop).` A nonempty check value produces a `Check:` line containing that value. The returned prompt ends with a newline.

## Parameters

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `Dir` | `[string]` | None specified | The work folder value placed in the task block after `Work folder:`. |
| `Files` | `[string[]]` | None specified | The file values listed in the task block, each prefixed with two spaces and a hyphen. |
| `Check` | `[string]` | None specified | The check value used to create the `Check:` line, or the no-check text when it is empty. |
| `ExecutionProse` | `[string]` | None specified | Optional prose inserted between the fixed instructions and the task block after trimming. |
| `Brief` | `[string]` | None specified | The brief inserted into the task block after trimming. |

The parameters are declared by the `New-PiecePrompt` function's `param` block. `Files` is the only array parameter; the other four parameters are strings.

## Exit codes and output

The file defines a function and does not show a script-level exit statement or an explicit exit-code assignment. The function's output is the prompt string returned by `return`. Its output includes the fixed instruction text, the optional execution prose, and the task block assembled from the supplied values. The file itself does not show any file writing, logging, provider call, process launch, or other output operation.

When `Check` is empty, the generated check line is exactly `Check: none (prose piece: write it and stop).` When `Check` is nonempty, the generated check line begins with `Check: ` followed by the supplied check value. The fixed instructions are joined to the remaining sections with newline characters, and the final returned string has one trailing newline.

## Example

pwsh -NoProfile -NonInteractive -Command "Import-Module ./bin/piece-prompt.ps1; New-PiecePrompt -Dir '/path/to/project' -Files @('docs/tools/piece-prompt.md') -Check 'pwsh -NoProfile -File bin/doc-check.ps1 -Path docs/tools/piece-prompt.md' -ExecutionProse 'Write the operator page.' -Brief 'Document the function parameters and output.'"
