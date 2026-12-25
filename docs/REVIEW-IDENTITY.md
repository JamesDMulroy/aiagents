# Review identity

## Purpose

A review must examine the same piece of work that will later be accepted. The review identity is the record used to tell whether that is still true. It protects the review from being mistaken for evidence about a different branch or changed files.

## What is recorded

When a review starts, the review script records the repository branch and a content hash for each file in the piece. These values identify the exact source that the reviewer examined. The acceptance receipt stores the identity that held when the review ended. Acceptance then rebuilds the full evidence and compares its hash before the piece is accepted.

## What voids a review

The review is void if the repository branch changes during the review. It is also void if any file in the piece changes during the review. In either case, the review no longer describes the source that acceptance must verify.

The operator message says `Git identity changed during review` or `Git identity changed after review`, followed by the field name, such as `branch` or `files`. A void review leaves the production record in the `done` folder so the piece is reviewed again. The record is not treated as successful evidence for the changed source.

## What does not void a review

While a review runs, other pieces may be committed to the same repository. Those commits move `HEAD` and the index, but that alone does not void the review. If the branch and every file in this piece still match the recorded identity, the review remains about the same piece.

## What the operator sees

The review result identifies whether the recorded branch or piece files changed. A changed branch or file identity produces the matching void message. A review that reaches its end has an acceptance receipt containing the ending identity. Acceptance performs the complete evidence rebuild and checks its hash rather than relying only on the earlier review message.

## What to do

If the review is void, do not accept the piece from that review. Leave the production record in `done`, confirm that the source changes are intentional, and run the review again. If only unrelated pieces were committed, no restart is needed; continue when the recorded branch and all files in this piece still match. If acceptance reports a hash mismatch, investigate the changed evidence or source and repeat the review after the intended state is ready.
