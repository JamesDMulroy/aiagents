# sf-status: what every worker slot is doing

`bin/sf-status.sh` reads the chain folders under `$SF_SPOOL/chains` and prints what each slot is doing. It is read-only: it never writes,
moves or deletes anything.

## Settings (environment)

| Setting | Default | Meaning |
| --- | --- | --- |
| `SF_SPOOL` | `/var/lib/sf-agents/spool` | Spool root. |
| `SF_SLOTS` | `4` | Number of chains that should be active. Digits only. |
| `SF_STALL_MIN` | `45` | Minutes without a ledger row after which an active chain is stalled. Digits only. |
| `SF_NOW` | the clock | Fixed "now" as ISO 8601 UTC, such as `2026-12-02T09:00:00Z`. |

## Terms

- Active chain: at least one `pieces/*.job` and no `HOLD`. Held chain: a `HOLD` and at least one piece.
- Stalled: an active chain whose newest row in `chains/ledger.tsv` is older than `SF_STALL_MIN` minutes, or that has no row.
- A chain with no `pieces/*.job` is not listed.

## The three forms

Every form starts with `slots <active>/<SF_SLOTS> waiting=<w> held=<h> stalled=<s> failed=<f>`. `waiting` counts the pieces of active chains,
`failed` counts every `failed/*.job`.

- `sf-status.sh`: then one line per active or held chain, sorted by name:
  `<chain> <state> item=<ITEM> piece=<piece> last=<stage>:<result> age=<minutes>m`. The state is `active`, `stalled` or `held`.
  Item and piece come from the first `pieces/*.job` by name. `item` is `-` without an `ITEM=` line. With no ledger row: `last=- age=-`.
- `sf-status.sh --failed`: then, instead of the chain lines, one line per failed piece:
  `<chain> <piece> item=<ITEM or -> <reason>`. The reason is the first 120 characters of `failed/<piece>.reason`, newlines as spaces.
- `sf-status.sh --json`: one line, a JSON object with `slots`, `active`, `waiting`, `held`, `stalled`, `failed` and `chains`. Each chain
  has `chain`, `state`, `item`, `piece`, `last` (all strings, `-` when empty) and `age_min` (a number, `null` with no ledger row).

## Exit codes

- `0`: the active count equals `SF_SLOTS` and no chain is stalled.
- `1`: a slot is empty or a chain is stalled.
- `2`: an unknown argument, a bad setting or a missing spool folder; the message on stderr starts with `sf-status: `.
