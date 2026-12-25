from __future__ import annotations

import importlib.util
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_piece_guard_paths_follow_checkout() -> None:
    module = load_module("piece_guard_portability", ROOT / "bin" / "piece_guard.py")

    assert Path(module.GATE).resolve() == (ROOT / "bin" / "piece.ps1").resolve()
    assert Path(module.GUIDE).resolve() == (ROOT / "docs" / "AI-ROUTING.md").resolve()
    assert module.GATE in module.HOW
    assert module.GUIDE in module.HOW


def test_shim_gate_paths_follow_checkout() -> None:
    module = load_module("ai_gate_check_portability", ROOT / "shims" / "ai_gate_check.py")

    assert Path(module.GATE).resolve() == (ROOT / "bin" / "piece.ps1").resolve()
    assert Path(module.GUIDE).resolve() == (ROOT / "docs" / "AI-ROUTING.md").resolve()
