# Item close gates

## 1. Why

A false tick is worse than an open box. An open box says that work or evidence is
still missing. A false tick hides that fact and lets later steps rely on a claim
that was never proved. The close step is deterministic, repeatable, and atomic.
It recomputes every run from the item record, the piece records, the evidence,
and the current files. It does not rely on a previous run, a cached decision, or
an informal explanation.

The step should be safe to run again after an interruption. It first reads the
complete input state, checks each required condition, and writes the resulting
box state as one decision. A failure leaves boxes unticked and reports the exact
condition that prevented progress. Passing once is not a permanent fact: a later
run checks the same conditions again.

## 2. Piece list complete

The plan marks each item record with `listComplete: true` only when every piece
the item needs is planned. A piece is part of the plan when it has an item
association, a stable id, an assigned scope, and a stated acceptance condition.
The list must include ordinary work, review work, and any lead-owned work that is
needed before the item can close. Omitting a small piece is still an incomplete
plan.

The gate checks this marker before it considers any box. Without it, the step
prints `item <id>: piece list not complete` and ticks nothing. It does not infer
that the list is complete from the number of records, from their order, or from
the presence of evidence. The marker is a deliberate plan decision and must be
true in the input record.

## 3. Lead steps

Steps only the lead can do are rows in the item record under `leadSteps`. Every
row has an id and an evidence text. The id identifies the required action; the
evidence text states what was observed or recorded to show that action is done.
Evidence should be concise, specific, and stable enough for another run to read.

A row with empty evidence blocks the tick. Whitespace-only evidence is empty as
well. The script never infers completion from a neighboring row, a piece status,
or a message outside the item record. If a lead step is not needed, it should not
be included as a required row. If it is included, its evidence must be filled
before the gate can proceed.

## 4. Content hash

Each accepted piece records `acceptedHash`. The step computes or reads
`currentHash` and compares it with the accepted value every run. The comparison
protects the acceptance decision from later edits, partial rewrites, and changes
made after review. A missing hash is not treated as a match.

When a mismatch is found, the step unticks all four boxes and prints
`item <id>: piece <piece> changed after acceptance; boxes unticked`. The piece
must then be inspected, reviewed again when appropriate, and accepted with a new
hash. The gate does not preserve an old tick merely because the changed content
looks minor or because other pieces still match.

## 5. Stage order

The stages are ordered: built, reviewed, pushed, verified. Each stage needs the
one before it. A record cannot be reviewed before it is built, pushed before it
is reviewed, or verified before it is pushed. The gate checks the order on every
run and does not repair an out-of-order record by moving a box.

Each box represents the stage named by that box, not a general impression that
the item is nearly done. Evidence for a later stage cannot substitute for a
missing earlier stage. If a prerequisite becomes invalid, dependent boxes are
unticked so the record again describes the actual state.

## 6. Running the gate

Run `python bin/item-close.py --queue Q --plan PLAN --board BOARD --dry-run`
to inspect decisions. Omit `--dry-run` to apply each four-box decision using
the atomic board writer. The close hook calls the same command.

Each plan key names one board heading. The values explicitly enumerate the
piece IDs and any lead checks. For example

```json
{
  "item-7": {
    "listComplete": true,
    "pieces": ["piece-a", "piece-b"],
    "leadSteps": [{"id": "inspection", "evidence": "Inspection log 17, pass"}]
  }
}
```

A legacy list alone cannot assert completeness. Review the plan before
setting the marker. A live deployment or browser inspection needs its own
lead step when applicable. Do not infer either from a Git push.

The acceptance transaction stores a SHA-256 digest of the ordered relative
paths and file digests in `acceptance/<piece>.json`. It also binds the
producer bytes and QC receipt. The gate rereads all of these, checks the
item ID, scope and passing check, and requires the matching producer hash
in a verified ticket in `closing/closed`. The two archived receipts must
name the same full commit. A changed file, missing receipt, or stale item
association leaves all four boxes open. Older receipts lacking these
bindings need a new review. Never synthesize a historical acceptance hash
from current files.
