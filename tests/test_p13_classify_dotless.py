"""Regression tests for dotless file classification; covers: 0.P13."""

import importlib.util
from pathlib import Path


def classify_files(files):
    spec = importlib.util.spec_from_file_location(
        "browser_review_dotless", Path.cwd() / "bin/browser-review.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.classify_files(files)


def test_dotless_names_are_backend():
    assert classify_files(["html"]) == ["backend"]
    assert classify_files(["docs/md"]) == ["backend"]
    assert classify_files(["src/css", "a/b/svg"]) == ["backend"]
    assert classify_files(["Makefile"]) == ["backend"]


def test_existing_suffix_classification_is_unchanged():
    assert classify_files(["a/Page.HTML"]) == ["page"]
    assert classify_files(["x.css"]) == ["ui"]
    assert classify_files(["docs/a.md"]) == ["user-facing-text"]
    assert classify_files(["tests/a.md"]) == ["backend"]
    assert classify_files([r"a\b\c.svelte"]) == ["ui"]


def test_dotfile_keeps_its_suffix():
    assert classify_files([".md"]) == ["user-facing-text"]
