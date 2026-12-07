import importlib.util
from pathlib import Path

import pytest

PATH = Path(__file__).resolve().parents[1] / "bin" / "browser-review.py"
spec = importlib.util.spec_from_file_location("browser_review_summary_mod", PATH)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)


def test_all_allowed_plural():
    gates = {"p1": (True, "x"), "p2": (True, "y")}
    assert mod.browser_summary(gates) == "Browser review: all 2 pieces may pass"


def test_all_allowed_single():
    assert mod.browser_summary({"p1": (True, "x")}) == "Browser review: all 1 piece may pass"


def test_some_held_in_order():
    gates = {"p1": (True, "x"), "p2": (False, "y"), "p3": (False, "z")}
    assert mod.browser_summary(gates) == "Browser review: 1 of 3 may pass; held: p2, p3"


def test_none_allowed():
    gates = {"b": (False, "x"), "a": (False, "y")}
    assert mod.browser_summary(gates) == "Browser review: 0 of 2 may pass; held: b, a"


@pytest.mark.parametrize(
    "bad",
    [{}, [], [("p1", (True, "x"))], {"p1": (1, "x")}, {"p1": (True, 5)}, {"p1": [True, "x"]}, {"p1": (True,)}],
)
def test_invalid_raises(bad):
    with pytest.raises(ValueError):
        mod.browser_summary(bad)
