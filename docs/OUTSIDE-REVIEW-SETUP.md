# Outside review setup

## 1. When a review applies

The `classify_files(files)` function in `bin/browser-review.py` classifies `.html` and `.htm` as `page`; `.css`, `.scss`, `.svg`, `.png`, `.jpg`, `.jpeg`, `.webp`, `.tsx`, `.jsx`, `.vue` and `.svelte` as `ui`; `.md`, `.txt` and `.rst` outside a `tests` folder as `user-facing-text`; and everything else as `backend`. A review is needed if any file is `page`, `ui` or `user-facing-text`. Only pieces whose files are all `backend` skip this stage. See [outside review background](OUTSIDE-REVIEW.md) and [browser review background](BROWSER-REVIEW.md).

## 2. Account setup

The owner signs in a dedicated review account once in the browser. Keep its private instructions outside the repository. The repository stores no credentials and no private text.

## 3. Starting a review

Set `"browserGate": true` in the queue's `close.json`. The close step then runs `python bin/browser-review.py gate` for every accepted piece. It keeps a piece's files out of the commit until the piece has a review receipt with verdict `accept`.

## 4. Recording evidence

Save the reviewer's answer and any screenshots. Then write the receipt to `<queue>/browser/<id>.json`. It holds `piece_id`, `artifact_sha256`, `reviewer` (`external-browser`), `verdict` (`accept` or `reject`) and an `evidence` list that names the saved files. The fields and the steps are in [browser review background](BROWSER-REVIEW.md).

## 5. If the browser is unavailable

The item stays open until the browser review can be completed. Never write a receipt without the review evidence.
