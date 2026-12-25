# PUBLIC-REVIEW.md

## Purpose

A public repository must hold no private setup. Every machine, worker, model, host, account or path choice is a setting, and the maintainer's own values are neither in the files nor the defaults.

## Steps

1. Run `python tools/private-scan.py --root <repository folder>`: it lists file, line and pattern name for every tracked file, never the matched text (patterns: `tests/test_no_private_literals.py`; extra ones through `AIA_PRIVATE_PATTERNS_FILE` and `AIA_PRIVATE_WORDS`)
2. Fix every hit at its source: a value becomes a setting, a fixture gets a neutral name
3. Run the tests `tests/test_no_private_defaults.py`, `tests/test_no_private_literals.py` and `tests/test_no_private_paths.py`
4. Read every file the scan skipped (binary, too large, over the file cap) by hand
5. Check git history of the default settings files for earlier private values

## Findings

Each finding becomes one small piece (one file, one fix: move the value into a setting with a neutral default, add a test). Allowed matches go in the allow file with a one-line reason, never a blanket pattern.

## Repeat for other repositories

Run the same steps on each other public repository and record the result per repository.
