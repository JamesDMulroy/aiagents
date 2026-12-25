# Lead review of guarded pieces

Some pieces touch files that a worker must never review, such as payment or
sign-in code. You name those files with the `leadOnly` setting. This page shows
how such a piece gets its review.

## Settings

In `routing.json`:

```json
{"qc": {"leadReviewers": ["reviewer-a"]}, "leadOnly": "checkout|auth"}
```

`leadOnly` is a pattern matched against the files of a piece.
`qc.leadReviewers` lists the names allowed to record a lead verdict. A name
must match exactly, including upper and lower case.

If no `leadOnly` pattern is set, every run stops with exit code 2 and reviews
nothing. The lead route does not need a worker reviewer (`qc.to`).

The reviewer name is typed by whoever runs the command. It records which name
took the decision; it does not prove who was at the keyboard. Keep the review
folder and the settings file writable only by people you trust.

## What a normal run does

A piece whose files match `leadOnly` is never sent to a worker for review.
Every normal run of `bin/qc-tick.ps1` counts the waiting pieces and ends with a
line such as:

```
LEAD REVIEW REQUIRED: 3 piece(s) | oldest 42 min
```

## Step 1: prepare

```
pwsh -NoProfile -File bin/qc-tick.ps1 -Queue my-queue -LeadPrepare -LeadDir review
```

This writes `review/<id>.evidence.md` for waiting pieces, six per run unless
you pass `-Max`, and prints:

```
lead review prepared: <id> evidence_sha256=<hash>
```

It also refreshes its own working copy of the evidence under the queue's `qc`
folder. It moves no piece, writes no receipt and calls no worker.

## Step 2: review

A named lead reviewer reads the evidence file and writes
`review/<id>.verdict.txt` with three lines:

```
ACCEPT
Totals are rounded once, after tax.
<the evidence_sha256 that was printed>
```

Line 1 is `ACCEPT` or `REJECT`. Line 2 is the reason. Line 3 is the hash.

## Step 3: record

```
pwsh -NoProfile -File bin/qc-tick.ps1 -Queue my-queue -LeadRecord -LeadDir review -LeadReviewer reviewer-a
```

The name must be listed in `qc.leadReviewers`. If it is not, the run stops with
exit code 2. No worker is called. The receipt stores the reviewer name and
`reviewer_class` `lead`. Pieces without a verdict file stay waiting.

## A verdict counts only for the evidence it names

If the piece changed after the review, the run prints
`lead verdict is for different evidence` and accepts nothing. Prepare and
review the piece again. A verdict file with a wrong first line or a missing
hash prints `lead verdict is invalid`.
