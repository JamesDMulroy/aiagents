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

## 6. Where it lives

`bin/item-gate.py` contains the gate rules, including list completeness, lead
step evidence, stage order, and the all-or-nothing box decision. It is the place
to look when a close result disagrees with the item record.

`bin/item-stale.py` performs the hash check. It detects whether accepted content
still matches the current content and supplies the stale-piece result to the
gate. Hash checking is a separate concern so it can be reasoned about and
verified without changing the stage rules.

`bin/item-tick-gated.py` is the entry point. It calls `bin/item-gate.py`, then
`bin/item-stale.py` as needed, and then calls `bin/item-tick.py` only after the
gates pass. The entry point must keep failure output explicit and must not turn a
failed precondition into a successful tick.

Nothing opens a window and nothing kills a process.

## 7. Example evidence file

The following is a small shape example. It shows the three top-level collections
used by the close step. Real records may contain additional fields, but those
fields must not weaken the checks above. The hash values below are placeholders
for illustration; an actual record uses values produced from the accepted and
current content.

```json
{
  "items": [
    {
      "id": "item-7",
      "listComplete": true,
      "leadSteps": [
        {
          "id": "lead-check",
          "evidence": "Recorded the required final inspection."
        }
      ],
      "boxes": {
        "built": true,
        "reviewed": true,
        "pushed": true,
        "verified": false
      }
    }
  ],
  "evidence": {
    "item-7": [
      "Build result is recorded.",
      "Review result is recorded.",
      "Verification remains open."
    ]
  },
  "records": [
    {
      "item": "item-7",
      "piece": "piece-a",
      "acceptedHash": "hash-before",
      "currentHash": "hash-before"
    }
  ]
}
```
