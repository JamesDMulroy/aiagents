"""Pure ordered item-stage aggregation tests. Covers: 0.P12."""

import copy
import importlib.util
from pathlib import Path

import pytest


ROOT = Path(__file__).resolve().parents[1]
MODULE_PATH = ROOT / "bin" / "item-stages.py"
STAGES = ("worked", "qc", "pushed", "verified")


@pytest.fixture
def derive_stages():
    """Load the future implementation only when a test executes."""
    spec = importlib.util.spec_from_file_location("item_stages", MODULE_PATH)
    if spec is None or spec.loader is None:
        raise ImportError("cannot load item stages module")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.derive_stages


def _piece_evidence(**overrides):
    evidence = {stage: True for stage in STAGES}
    evidence.update(overrides)
    return evidence


def test_two_complete_pieces_aggregate_all_stages_true(derive_stages):
    piece_ids = ["piece-a", "piece-b"]
    evidence = {piece_id: _piece_evidence() for piece_id in piece_ids}
    result = derive_stages(piece_ids, evidence)
    assert {stage: result[stage] for stage in STAGES} == {stage: True for stage in STAGES}
    assert result["reasons"] == []


def test_partial_work_blocks_every_later_aggregate_stage(derive_stages):
    piece_ids = ["piece-a", "piece-b"]
    evidence = {"piece-a": _piece_evidence(),
                "piece-b": _piece_evidence(worked=False)}
    result = derive_stages(piece_ids, evidence)
    assert result["worked"] is False
    assert result["qc"] is result["pushed"] is result["verified"] is False
    assert any("piece-b" in reason and "worked" in reason for reason in result["reasons"])


def test_partial_qc_blocks_pushed_and_verified(derive_stages):
    piece_ids = ["piece-a", "piece-b"]
    evidence = {"piece-a": _piece_evidence(),
                "piece-b": _piece_evidence(qc=False)}
    result = derive_stages(piece_ids, evidence)
    assert result["worked"] is True
    assert result["qc"] is result["pushed"] is result["verified"] is False
    assert any("piece-b" in reason and "qc" in reason for reason in result["reasons"])


def test_pushed_evidence_cannot_bypass_missing_qc(derive_stages):
    result = derive_stages(["piece-a"], {
        "piece-a": _piece_evidence(qc=False, pushed=True, verified=True)
    })
    assert result["worked"] is True
    assert result["qc"] is result["pushed"] is result["verified"] is False


def test_verified_evidence_cannot_bypass_missing_push(derive_stages):
    result = derive_stages(["piece-a"], {
        "piece-a": _piece_evidence(pushed=False, verified=True)
    })
    assert result["worked"] is result["qc"] is True
    assert result["pushed"] is result["verified"] is False
    assert any("piece-a" in reason and "pushed" in reason for reason in result["reasons"])


def test_missing_null_or_truthy_string_is_incomplete(derive_stages):
    for stage, value in (("worked", ...), ("qc", None), ("pushed", "yes")):
        evidence = _piece_evidence()
        if value is ...:
            evidence.pop(stage)
        else:
            evidence[stage] = value
        result = derive_stages(["piece-a"], {"piece-a": evidence})
        stage_index = STAGES.index(stage)
        assert all(result[later] is False for later in STAGES[stage_index:])
        assert any("piece-a" in reason and stage in reason for reason in result["reasons"])


def test_missing_piece_evidence_identifies_each_missing_stage(derive_stages):
    result = derive_stages(["piece-a"], {})
    assert all(result[stage] is False for stage in STAGES)
    assert all(any("piece-a" in reason and stage in reason for reason in result["reasons"])
               for stage in STAGES)


def test_empty_duplicate_or_malformed_piece_list_is_rejected(derive_stages):
    invalid_inputs = [
        ([], {}),
        (["piece-a", "piece-a"], {"piece-a": _piece_evidence()}),
        ([""], {"": _piece_evidence()}),
        ([None], {}),
        ([7], {}),
        ("piece-a", {"piece-a": _piece_evidence()}),
    ]
    for piece_ids, evidence in invalid_inputs:
        with pytest.raises(ValueError):
            derive_stages(piece_ids, evidence)


def test_malformed_evidence_top_level_is_rejected(derive_stages):
    with pytest.raises(ValueError):
        derive_stages(["piece-a"], None)


def test_input_records_are_not_mutated(derive_stages):
    piece_ids = ["piece-a", "piece-b"]
    evidence = {"piece-a": _piece_evidence(),
                "piece-b": _piece_evidence(qc=False)}
    before = copy.deepcopy((piece_ids, evidence))
    derive_stages(piece_ids, evidence)
    assert (piece_ids, evidence) == before
