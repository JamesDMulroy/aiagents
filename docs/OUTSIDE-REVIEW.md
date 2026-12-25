# Outside review: a browser check by a second assistant

## What it is

The outside review is a browser check by a second AI assistant. You use that assistant through its web page in a browser. You do not use a worker account for it.

The reviewer looks at the work after ordinary QC. It checks how pages look and how the words read. It does not replace QC.

## When it applies

The outside review applies to any piece that changes pages, user interface or user-facing text. The `classify_files(files)` function in `bin/browser-review.py` decides this. If it reports `page`, `ui` or `user-facing-text`, the review is needed. Only a piece whose files are all `backend` does not need it.

The review is a separate stage after QC. For the rules and the command-line tool, see `docs/BROWSER-REVIEW.md`.

## The reviewer and its account

Which reviewer to use, and which account it uses, is a local setting. The owner of the toolkit keeps that setting. It is not written in this repository.

A maintainer writes the steps for switching accounts in the local process file. That file stays outside this repository.

## It does not depend on worker quota

The review step must never stop because a worker account is out of quota. The reviewer uses a different account, so a worker's quota limit does not block the review.

## What the reviewer is given

For visual work, the reviewer gets screenshots of the changed pages. For wording work, it gets the text that changed.

Every review also gets the piece id and the artifact digest. The digest must be the piece's current digest. A review of an older digest does not count after the piece changes.

Use a fresh conversation for the review. The reviewer should not have seen the work before.

## What gets recorded

Record the answer in a receipt file at `<queue>/browser/<id>.json`. The record holds:

- the piece id,
- the artifact digest,
- the reviewer,
- the verdict, which is `accept` or `reject`,
- evidence references, one for the saved answer and one for each screenshot or text file.

Each evidence reference must point to something a person can open later.

Then check the record with `python bin/browser-review.py gate`. The close step of the queue runs the same check.

## What stays out of this repository

Account names, addresses, browser profile names and the steps for switching accounts never go in this repository. Keep them in the local process file.

The same rule covers host names, machine names and personal paths.
