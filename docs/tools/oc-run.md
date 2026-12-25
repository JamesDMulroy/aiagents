# oc-run.ps1

## Purpose

`oc-run.ps1` is a PowerShell wrapper for headless OpenCode Go operations. It
loads `opencode-launch.ps1`, then provides two information-oriented modes:
`-List` calls `oc-models`, and `-Usage` calls either `oc-usage -Tokens` or
`oc-usage -Json`. Run it when an operator needs the available models or the
current usage information exposed by those launch helpers.

The script also retains parameters for a headless prompt run, including a
model, prompt, repository directory, session, and title. However, supplying
`-Prompt` or `-PromptFile` is deliberately rejected before a run is started.
The rejection directs the operator to the piece gate, which requires a small
piece, a file list, and a check. A call without `-List`, `-Usage`, `-Prompt`,
or `-PromptFile` is rejected because a prompt or prompt file is required.

## Parameters

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `Model` | `[string]` | `'kimi'` | Model value used for a prompt run and included in the piece-gate guidance. |
| `Prompt` | `[string]` | None | Prompt text; its presence causes the script to print piece-gate guidance and exit. |
| `PromptFile` | `[string]` | None | Path value for a prompt file; its presence causes the script to print piece-gate guidance and exit. |
| `Dir` | `[string]` | None | Directory value collected for a prompt-run parameter set. |
| `Session` | `[string]` | None | Session value collected for a prompt-run parameter set. |
| `Title` | `[string]` | None | Title value collected for a prompt-run parameter set. |
| `Json` | `[switch]` | Off | Selects JSON usage output when used with `-Usage`. |
| `List` | `[switch]` | Off | Selects model-list output by calling `oc-models`. |
| `Usage` | `[switch]` | Off | Selects usage output by calling `oc-usage`. |

The script checks `-List` before `-Usage`; if both switches are supplied,
the list branch is selected. The prompt rejection check occurs before the
later prompt validation and run-parameter construction. The table describes
the parameter declarations and the branches shown in the script; it does not
add behavior beyond those branches.

## Exit codes and output

`-List` calls `oc-models` and then exits with code `0`. `-Usage` calls
`oc-usage -Json` when `-Json` is present, otherwise it calls
`oc-usage -Tokens`, and then exits with code `0`.

When `-Prompt` or `-PromptFile` is supplied, the script writes a message to
standard error explaining that headless runs go through the piece gate,
including the gate command shape and the one-small-piece rule, then exits
with code `2`. When neither information switch nor prompt parameter is
supplied, it writes `oc-run: -Prompt or -PromptFile is required.` to standard
error and exits with code `2`. If the `oc-run` call reaches its `catch`, the
exception message is written to standard error and the script exits with code
`2`. The final path exits with `$LASTEXITCODE`, described by the code as the
exit code from `oc-run`.

## Example

```powershell
pwsh -NoProfile -File .\bin\oc-run.ps1 -Usage -Json
```
