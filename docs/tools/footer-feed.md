# footer-feed.ps1

## Purpose

`footer-feed.ps1` runs a JSON-line input/output feed for the AI status footer. It
is intended for a caller that supplies the process identifier or tab token of
the tab whose lifetime the feed should follow. The script imports the
`AIAgents` module, marks the worker as a status worker, and sets the silent
execution environment flag before it begins reading input.

For a token-based invocation, the script resolves the tab owner and uses the
owner's process identifier and creation time. If no owner is resolved, it
removes the module and exits successfully. For a process-based invocation, it
records the target process creation time; if that process cannot be found, the
script throws. While input remains available, each input line is parsed as
JSON. A positive `Width` value updates the state width, and the script emits a
compressed JSON representation of the generated panel frame. The feed stops
when input ends or when the target process no longer has the recorded creation
time. The `All` switch controls the corresponding state flag for the generated
frame.

## Parameters

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `TabPid` | `int` | `0` | Process identifier used to identify the tab owner when `TabToken` is not supplied. |
| `TabToken` | `string` | empty string | Token used to resolve the tab owner. When supplied, its resolved process identifier becomes the target. |
| `GiveUpSeconds` | `int` | `90` | Timeout passed to tab-owner resolution. |
| `All` | `switch` | not present | Sets the feed state `All` value to true when supplied. |

At least one of `TabPid` and `TabToken` is required. The script accepts one
JSON value per input line. If that value has a positive integer `Width`, the
feed stores it as the width used for the next frame.

## Exit codes and output

When a token does not resolve to an owner, the script exits with code `0` after
removing the `AIAgents` module. Normal input produces one compact JSON line per
processed input line; that line is the JSON serialization of the panel frame.
If processing an input line raises an exception, the script writes a compact
JSON object with an `Error` property containing the exception message and then
continues reading input. The module is removed when the feed finishes.

If neither `TabPid` nor `TabToken` is supplied, the script throws
`TabPid or TabToken is required.` If a process-based target cannot be found, it
throws a message containing `Process <pid> not found.` Other terminating errors
are not converted into a documented success result by this script.

## Example

pwsh -NoProfile -File .\bin\footer-feed.ps1 -TabPid 1234 -GiveUpSeconds 90
