# browser-review: is the browser review of this piece complete?

A piece of work normally goes through production, QC, push and verify. A piece that changes pages, user interface or user-facing text needs one more
stage: a review in a real browser by a second AI assistant, working from screenshots (visual work) or from the text (wording). That stage sits after
QC and before the piece is marked done. `classify_files(files)` in `bin/browser-review.py` classifies `.html` and `.htm` as `page`; `.css`, `.scss`,
`.svg`, `.png`, `.jpg`, `.jpeg`, `.webp`, `.tsx`, `.jsx`, `.vue` and `.svelte` as `ui`; and `.md`, `.txt` and `.rst` as `user-facing-text` unless
the path contains a `tests` folder. Suffix matching is case-insensitive.
A file name with no dot has no suffix, so a file named `html` is `backend`. Everything else is `backend` too.
`bin/browser-review.py` looks at the review evidence and says whether the piece
is ready to be marked done or must be held. It looks only at the values it is given, and it uses only the Python standard library.

## The command line

The file `bin/browser-review.py` has one sub-command, `gate`, which assesses one piece from files:

    python bin/browser-review.py gate --record <record.json> [--acceptance <ACCEPTANCE.json>] [--receipt <receipt.json>] [--json]

- `--record` (required): the queue record of the piece. It must hold `id` and `files`.
- `--acceptance`: the QC acceptance receipt. A missing, unreadable or non-matching receipt gives `qc-not-accepted`; it never lets a piece through.
- `--receipt`: the browser review receipt described below.
- `--json`: print `{"allowed": ..., "note": ...}` instead of the note alone.

Exit codes: 0 the piece may pass, 3 held, 2 the input could not be assessed (the reason is printed after `browser review input error: `).

The main function is `assess_browser_review(piece, receipt=None)`, which you can also call from your own Python code. The file name has a hyphen,
so it cannot be imported with a plain `import`. Load it from its path, as the worked example below does.

The caller is responsible for the parts the function does not do. The function does not read any file, does not open or check the evidence
references, and does not prove that a screenshot or a review claim is true. A receipt is not authentication. The caller must supply the real
classifications and the real current digest of the piece, and must record the reviewer's answer faithfully.

## The input

The function takes two arguments. Each is a Python mapping (for example, parsed JSON objects).

### `piece` (required)

If `piece` is not a mapping, the function raises `ValueError` with the message `piece must be a mapping`.

- `id` (required): a string that is not empty after leading and trailing whitespace is removed.
  Otherwise: `piece.id must be a nonempty string`.
- `artifact_sha256` (required): a string of exactly 64 characters, each a hex digit (0-9, a-f or A-F).
  Otherwise: `piece.artifact_sha256 must contain exactly 64 hex characters`.
- `classifications` (required): a non-empty list. Each entry must be one of `page`, `ui`, `user-facing-text`, `backend`.
  Otherwise: `piece.classifications must be a nonempty list of known kinds`.
- `qc_state` (optional): any value. Only the exact string `accepted` counts as QC accepted. A missing field, or any other value, counts as not accepted.

Any other key in `piece` is ignored. A list made by `classify_files(files)` fits the `classifications` field.
Duplicates in the list are allowed.

### `receipt` (optional)

The receipt is the record of the browser review. It is optional, and its default is `None`. It is looked at only when the piece needs a review (see
below). For a piece that does not need one it is ignored, even if it is malformed.

| Field | What the code accepts |
| --- | --- |
| `piece_id` | Must be equal to the piece's `id`. The comparison is exact: nothing is trimmed or changed. |
| `artifact_sha256` | Must be equal to the piece's `artifact_sha256`. The comparison is exact, so upper-case and lower-case digits differ. |
| `reviewer` | Must be exactly the string `external-browser`. |
| `verdict` | Must be exactly `accept` or `reject`. |
| `evidence` | Must be a non-empty list, and every entry must be a string that is not empty after whitespace is removed. |

Any other key in the receipt is ignored. A missing field is treated as a wrong value.

## How it decides

First the piece is checked, and a bad piece raises `ValueError` as described above (the checks run in the order of the table: `piece`, `id`,
`artifact_sha256`, `classifications`). A bad piece is never silently let through.

The review is **required** when at least one classification is something other than `backend`. That means any of `page`, `ui` and
`user-facing-text`. If the list holds only `backend`, no review is required.

The reasons are collected in this order:

1. If `qc_state` is not exactly `accepted`, the reason `qc-not-accepted` is added. This is checked for every piece, whether or not a review is
   required. A browser review can never take the place of ordinary QC.
2. If a review is required, the receipt is checked:
   - The receipt is `None`: the stage state is `missing` and the reason `browser-review-missing` is added.
   - The receipt is not a mapping (anything other than `None` and a mapping): the stage state is `invalid` and the reason
     `browser-review-invalid-receipt` is added.
   - The receipt is a mapping: every check below is made, and every reason that applies is added, in this order:
     - `browser-review-piece-mismatch`: `piece_id` differs from the piece's `id`.
     - `browser-review-artifact-mismatch`: `artifact_sha256` differs from the piece's `artifact_sha256`. This is how evidence is tied to the piece: the
       receipt must carry the same digest as the piece's current digest, so a receipt made for an earlier digest is stale and is refused. The code
       does not say how the caller works the digest out.
     - `browser-review-unsupported-reviewer`: `reviewer` is not `external-browser`.
     - `browser-review-invalid-verdict`: `verdict` is not `accept` or `reject`.
     - `browser-review-invalid-evidence`: `evidence` is not a non-empty list of non-blank strings.

     If any of these reasons was added, the stage state is `invalid` and its evidence list is empty. If none was added, the evidence is copied into
     the result. Then a `verdict` of `accept` gives the state `accepted`, and a `verdict` of `reject` gives the state `rejected` and adds the reason
     `browser-review-rejected`.
3. If no review is required, the stage state is `not-required` and the receipt is not looked at.

The overall state is `held` when there is at least one reason, and `ready` when there are none. So a piece is `ready` only when QC is `accepted`
and the review is either not required or `accepted` with a matching receipt.

### Stage states

| `browser_review.state` | When |
| --- | --- |
| `not-required` | Every classification is `backend`. |
| `missing` | A review is required and the receipt is `None`. |
| `invalid` | A review is required and the receipt is not a mapping, or at least one receipt check failed. |
| `accepted` | A review is required, every receipt check passed, and the verdict is `accept`. |
| `rejected` | A review is required, every receipt check passed, and the verdict is `reject`. |

### Overall states

| `state` | When |
| --- | --- |
| `ready` | The list of reasons is empty. |
| `held` | The list of reasons holds at least one reason. |

## The output

The function returns a mapping with three fields:

- `state`: `ready` or `held`.
- `browser_review`: a mapping with three fields:
  - `required`: `true` or `false`, as described above.
  - `state`: one of `not-required`, `missing`, `invalid`, `accepted`, `rejected`.
  - `evidence`: the receipt's evidence list (a copy), when the stage state is `accepted` or `rejected`. In every other state it is an empty list.
- `reasons`: a list of the reason strings, in the order given above. It is empty when `state` is `ready`.

The function does not print anything and does not set an exit code. A malformed piece raises `ValueError`. The small loader in the worked example
prints the result as one line of JSON with sorted keys and ends with exit code 0. When the function raises, Python prints a traceback that ends with the
`ValueError` message on standard error and exits with code 1. That is Python's own behaviour, not something the module defines.

## Errors from the helper functions

Besides `assess_browser_review`, the module has helper functions (`browser_box`, `format_browser_note`, `browser_gates`, `browser_summary`). They raise
`ValueError` too. In the same way as above, each message is listed here with the cause:

- `assessment must hold browser_review.state`: the assessment given to `browser_box` or `format_browser_note` has no string `browser_review.state`.
- `pieces must be a nonempty list`: the `pieces` argument of `browser_gates` is not a list, or it is an empty list.
- `receipts must be None or a dict`: the `receipts` argument of `browser_gates` is neither `None` nor a dict.
- `each piece must be a dict`: an entry of `pieces` in `browser_gates` is not a dict.
- `duplicate piece id: ` followed by the id: two entries of `pieces` in `browser_gates` have the same `id`.
- `gates must be a nonempty dict`: the `gates` argument of `browser_summary` is not a dict, or it is an empty dict.
- `each gate must be a tuple of (bool, str)`: a value in `gates` of `browser_summary` is not a tuple of one bool and one string.

## Worked example

The loader below is not part of the tool. It reads one JSON object with two keys, `piece` and (optionally) `receipt`, from standard input, loads
`bin/browser-review.py` by its path, calls the function and prints the result. Run it from the top folder of the repository, with the input in a file
called `review-input.json`:

```bash
python3 -c "
import importlib.util, json, sys
spec = importlib.util.spec_from_file_location('browser_review', 'bin/browser-review.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
data = json.load(sys.stdin)
print(json.dumps(module.assess_browser_review(data['piece'], data.get('receipt')), sort_keys=True))
" < review-input.json
```

### An input that is ready

The piece changes user interface, QC accepted it, and the receipt matches the piece and carries a verdict of `accept`:

```ready-input
{
  "piece": {
    "id": "piece-one",
    "artifact_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "classifications": ["ui", "backend"],
    "qc_state": "accepted"
  },
  "receipt": {
    "piece_id": "piece-one",
    "artifact_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "reviewer": "external-browser",
    "verdict": "accept",
    "evidence": ["reviews/piece-one/answer.txt", "reviews/piece-one/width-390.png", "reviews/piece-one/width-1280.png"]
  }
}
```

The loader prints this on one line (spread over several lines here only to be easy to read):

```ready-output
{
  "browser_review": {
    "evidence": ["reviews/piece-one/answer.txt", "reviews/piece-one/width-390.png", "reviews/piece-one/width-1280.png"],
    "required": true,
    "state": "accepted"
  },
  "reasons": [],
  "state": "ready"
}
```

### An input that is not ready

QC has not accepted the piece yet, and the receipt was made for an earlier digest (the last character is `b`, not `a`):

```held-input
{
  "piece": {
    "id": "piece-one",
    "artifact_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    "classifications": ["page"],
    "qc_state": "pending"
  },
  "receipt": {
    "piece_id": "piece-one",
    "artifact_sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaab",
    "reviewer": "external-browser",
    "verdict": "accept",
    "evidence": ["reviews/piece-one/answer.txt"]
  }
}
```

```held-output
{
  "browser_review": {
    "evidence": [],
    "required": true,
    "state": "invalid"
  },
  "reasons": ["qc-not-accepted", "browser-review-artifact-mismatch"],
  "state": "held"
}
```

The piece is `held` for two reasons. QC has not accepted it, and the receipt belongs to a different digest. A new review of the current digest is needed.
The evidence list is empty because the receipt was refused.

## Turning the gate on for a queue

Set `"browserGate": true` in the queue's `close.json` to turn on browser review.
At close, the gate runs `python bin/browser-review.py gate --record <queue>/accepted/<id>.json --acceptance <queue>/acceptance/<id>.json`.
If `<queue>/browser/<id>.json` exists, the close step also passes it with `--receipt`.
The piece's `artifact_sha256` is the `receipt_sha256` value in its acceptance receipt.
A piece that does not pass is held: its files stay out of the commit, and the queue event reads `held piece <id>: browser review: <note>`.
Each close step runs the gate again. The piece passes, and its files go into the commit, once the receipt at
`<queue>/browser/<id>.json` has verdict `accept` and the same `artifact_sha256`.

## How to run the review itself

The tool only judges the record. The review is done by a person or an agent, with these general steps:

1. Make sure QC has accepted the piece, and work out the piece's classifications and its current digest.
2. For visual work, capture screenshots of the changed pages or components at each width the project requires. For wording, collect the changed text.
3. Open the second assistant in a browser, in a fresh conversation that has not seen the work being reviewed.
4. Give it the screenshots (or the text) together with the question: does this look and read right, and what is wrong if not?
5. Read the answer and decide the verdict: `accept` or `reject`.
6. Save the answer and the screenshots. For a queue, save the receipt at `<queue>/browser/<id>.json`. Build the receipt: the piece's `id` as
   `piece_id`, the piece's current `artifact_sha256`, the reviewer
   `external-browser`, the verdict, and an `evidence` list with one non-blank reference for each saved answer and screenshot. The tool only checks
   that each reference is a non-blank string, so make each one point to something a person can open later.
7. Call `assess_browser_review` with the piece and the receipt. If the result is `held`, read the `reasons`, fix what they name, and run it again.
   If the piece changes afterwards, its digest changes, and the old receipt no longer matches: the review must be done again.

## Error messages

For the piece file:

- `piece must be a mapping` — Supply the piece as a mapping such as a JSON object.
- `piece.id must be a nonempty string` — Give the piece a non-blank string ID.
- `piece.artifact_sha256 must contain exactly 64 hex characters` — Supply the piece's 64-character hexadecimal digest.
- `piece.classifications must be a nonempty list of known kinds` — Provide at least one supported classification.

For the queue record given to `gate --record`:

- `record must be a mapping` — Supply the record as a JSON object.
- `record.id must be a nonempty string` — Give the record a non-blank string ID.
- `record.files must be a nonempty list of nonempty strings` — List at least one changed file, with no blank entry.

For the assessment:

- `assessment must hold browser_review.state` — Include a `browser_review` mapping with a `state` field.

For the review receipt and batch:

- `pieces must be a nonempty list` — Supply at least one piece in the batch.
- `receipts must be None or a dict` — Supply the receipts as a mapping or leave them as `None`.
- `each piece must be a dict` — Make each item in the pieces list a mapping.
- `duplicate piece id: ` — Give every piece a unique ID.
- `gates must be a nonempty dict` — Supply at least one gate in the mapping.
- `each gate must be a tuple of (bool, str)` — Give each gate a boolean result and a string reason.
