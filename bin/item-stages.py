"""Pure aggregation of caller-validated item stage evidence. Covers: 0.P12."""

from collections.abc import Mapping
from typing import TypedDict, cast


_STAGES = ("worked", "qc", "pushed", "verified")


class StageSummary(TypedDict):
    worked: bool
    qc: bool
    pushed: bool
    verified: bool
    reasons: list[str]


def derive_stages(
    piece_ids: list[str],
    evidence: Mapping[str, Mapping[str, object]],
) -> StageSummary:
    """Aggregate stages in order; supplied evidence is trusted, not authenticated.

    Missing entries or any stage value other than the literal ``True`` are
    incomplete. This function has no receipt or lifecycle side effects.
    """
    if not isinstance(piece_ids, list) or not piece_ids:
        raise ValueError("piece_ids must be a nonempty ordered list")
    if any(not isinstance(piece_id, str) or not piece_id for piece_id in piece_ids):
        raise ValueError("piece IDs must be nonempty strings")
    if len(set(piece_ids)) != len(piece_ids):
        raise ValueError("piece IDs must be distinct")
    if not isinstance(evidence, Mapping):
        raise ValueError("evidence must be a per-piece mapping")

    reasons: list[str] = []
    complete: dict[str, bool] = {}
    for stage in _STAGES:
        stage_complete = True
        for piece_id in piece_ids:
            per_piece = evidence.get(piece_id)
            value = per_piece.get(stage) if isinstance(per_piece, Mapping) else None
            if value is not True:
                stage_complete = False
                reasons.append("{} is incomplete for piece {}".format(stage, piece_id))
        complete[stage] = stage_complete

    summary: dict[str, object] = {"reasons": reasons}
    prior_complete = True
    for stage in _STAGES:
        prior_complete = prior_complete and complete[stage]
        summary[stage] = prior_complete
    return cast(StageSummary, summary)
