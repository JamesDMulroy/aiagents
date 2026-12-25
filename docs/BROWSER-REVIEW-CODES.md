# Browser review reason codes

Every reason that `assess_browser_review` in `bin/browser-review.py` can give, in the order they appear in the script.

### qc-not-accepted

Given when the piece's `qc_state` is anything other than `accepted`.
The caller clears it by getting the piece through ordinary QC so that `qc_state` becomes `accepted`.

### browser-review-missing

Given when the piece needs browser review (any classification other than `backend`) and no receipt was passed.
The caller clears it by having the outside browser review done and passing its receipt.

### browser-review-invalid-receipt

Given when a receipt was passed but it is not a mapping.
The caller clears it by passing the receipt as a mapping with the expected fields.

### browser-review-piece-mismatch

Given when the receipt's `piece_id` is not exactly the piece's `id`.
The caller clears it by passing the receipt that was recorded for this piece, or by fixing its `piece_id`.

### browser-review-artifact-mismatch

Given when the receipt's `artifact_sha256` is not exactly the piece's current `artifact_sha256`.
The caller clears it by getting a new browser review of the current artifact and passing that receipt.

### browser-review-unsupported-reviewer

Given when the receipt's `reviewer` is not `external-browser`.
The caller clears it by passing a receipt from the outside browser reviewer, with `reviewer` set to `external-browser`.

### browser-review-invalid-verdict

Given when the receipt's `verdict` is neither `accept` nor `reject`.
The caller clears it by recording the verdict in the receipt as exactly `accept` or `reject`.

### browser-review-invalid-evidence

Given when the receipt's `evidence` is not a nonempty list of nonempty strings.
The caller clears it by adding at least one nonempty evidence reference, as a string, to the receipt.

### browser-review-rejected

Given when the receipt is valid but its verdict is `reject`.
The caller clears it by fixing what the reviewer rejected and passing a new receipt with an `accept` verdict.
