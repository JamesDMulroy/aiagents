# check-command.ps1

## Purpose

This script defines `Assert-CheckCommandSafe`, a validation function for a
PowerShell command represented as text. It parses the supplied command with
PowerShell's language parser and rejects commands that cannot be inspected
statically or that would use unsafe launch mechanisms. Run it when a command
is about to be accepted as automation input and must be checked before it is
executed. The function is intended to catch parse errors, unresolved command
targets, shell-association launches, window-opening commands, and indirect
dispatch to scripts or data paths.

The check examines every command syntax node in the parsed abstract syntax
tree. It permits explicit executable targets with `.exe`, `.com`, `.bat`, or
`.cmd` extensions. It also permits the listed interpreters and read commands,
including PowerShell, Python, Node, Ruby, Perl, Bash, `sh`, `Get-Content`,
`ConvertFrom-Json`, and `Select-String`. A command target must be a literal
string or an expandable string without nested expressions. Dynamic command
targets are rejected because their final executable cannot be resolved by the
checker.

## Parameters

The file contains no script-level `param` block. Its callable entry point is
the function below; the table records the function parameter declared in the
source.

| Name | Type | Default | Meaning |
| --- | --- | --- | --- |
| `Command` | `string` | None specified | PowerShell command text to parse and inspect for unsafe command targets, launch methods, and dispatch patterns. |

The function stores parser tokens and parse errors while parsing the command.
If parsing reports one or more errors, the function throws an error beginning
with `Check command has a PowerShell parse error:`. It then evaluates each
command node independently. Empty command-element collections are skipped.

## Exit codes and output

The source defines a function and does not define a script-level exit-code
mapping, pipeline output, or success message. On a command that passes all
checks, the function reaches the end without emitting output. On a rejected
command, it throws an error with one of the messages defined by the relevant
guard. Those guards cover parse errors, unresolved dynamic targets, rejected
file extensions, command-string evaluation by `Invoke-Expression` or `iex`,
shell-association launch commands such as `Start-Process`, `start`, and
`Invoke-Item`, window-opening commands such as `wt`, `explorer`, and `mshta`,
and `wscript` or `cscript` invocations that do not include the literal `//B`
switch.

For `cmd` or `cmd.exe`, the function inspects literal arguments following
`/c` or `/k`. It rejects `start` and `call` dispatch and rejects a dispatched
path whose extension is not `.exe`, `.com`, `.bat`, or `.cmd`. The function
does not claim that a permitted command is safe in every environment; its
observable behavior is limited to the syntax and target checks implemented in
the source.

## Example

`pwsh -NoProfile -Command "& { . .\\bin\\check-command.ps1; Assert-CheckCommandSafe 'Get-Content -LiteralPath /path/to/project/input.txt' }"`
