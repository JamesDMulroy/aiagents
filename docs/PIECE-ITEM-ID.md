## Purpose

One piece of work belongs to one item of the to-do list. The optional `-ItemId`
parameter writes that item into the piece log. This makes progress countable per
item. The value is recorded on the log entry as `itemId`.

## Rules

The parameter is optional. When it is left out, the log still contains the
`itemId` property, and its value is an empty string.

The value is logged exactly as supplied. The contract accepts `UP-AIA_2.b` and
keeps that exact value in `itemId`. The tested invalid value `bad id!` is
rejected. Its message names `ItemId`, and the command exits with code `2`.

The value `0.P12` is a valid item id. Letters, digits, dot, hyphen and
underscore are allowed. A call can be refused for another reason, for example
when it names more than three files. Such a call is logged with `result` set to
`refused`, and the `itemId` property still contains the supplied value.

Entries are written as JSON lines in the `pieces.jsonl` log file. Each line can
therefore be inspected for its `itemId` value and its `result` value.

## Example

```powershell
pwsh -NoProfile -File bin/piece.ps1 -To worker-a -Model m -Effort low -Dir local -Files 'a.txt,b.txt,c.txt,d.txt' -Brief x -ItemId 0.P12
```

This call names four files, which is more than three files, so the call is
refused. The item id itself is valid. The log line of the refused call contains:

```json
{"itemId":"0.P12","result":"refused"}
```
