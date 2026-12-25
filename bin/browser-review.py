"""Pure assessment of an outside browser review; covers: 0.P13."""

import re
from collections.abc import Mapping


# The caller supplies authoritative classifications, current artifact digest and
# ordinary QC state, and is responsible for recording trusted reviewer advice.
# Receipt fields are not authentication: this helper does not read artifacts,
# resolve evidence references, or prove that screenshots or review claims are true.
# Publication wiring and evidence verification belong to the caller.
def assess_browser_review(
    piece: Mapping[str, object], receipt: object = None
) -> dict[str, object]:
    """Return readiness, browser_review and reasons; malformed pieces raise ValueError."""
    if not isinstance(piece, Mapping):
        raise ValueError("piece must be a mapping")

    piece_id = piece.get("id")
    artifact_sha256 = piece.get("artifact_sha256")
    classifications = piece.get("classifications")
    if not isinstance(piece_id, str) or not piece_id.strip():
        raise ValueError("piece.id must be a nonempty string")
    if not isinstance(artifact_sha256, str) or re.fullmatch(
        r"[0-9a-fA-F]{64}", artifact_sha256
    ) is None:
        raise ValueError("piece.artifact_sha256 must contain exactly 64 hex characters")
    if (
        not isinstance(classifications, list)
        or not classifications
        or any(
            not isinstance(kind, str)
            or kind not in ("page", "ui", "user-facing-text", "backend")
            for kind in classifications
        )
    ):
        raise ValueError("piece.classifications must be a nonempty list of known kinds")

    required = any(kind != "backend" for kind in classifications)
    stage = {
        "required": required,
        "state": "missing" if required else "not-required",
        "evidence": [],
    }
    reasons = []
    if piece.get("qc_state") != "accepted":
        reasons.append("qc-not-accepted")

    if required:
        if receipt is None:
            reasons.append("browser-review-missing")
        elif not isinstance(receipt, Mapping):
            stage["state"] = "invalid"
            reasons.append("browser-review-invalid-receipt")
        else:
            receipt_reasons = []
            if receipt.get("piece_id") != piece_id:
                receipt_reasons.append("browser-review-piece-mismatch")
            # Exact identity is intentional; no coercion or digest normalization.
            if receipt.get("artifact_sha256") != artifact_sha256:
                receipt_reasons.append("browser-review-artifact-mismatch")
            if receipt.get("reviewer") != "external-browser":
                receipt_reasons.append("browser-review-unsupported-reviewer")
            verdict = receipt.get("verdict")
            if verdict not in ("accept", "reject"):
                receipt_reasons.append("browser-review-invalid-verdict")
            evidence = receipt.get("evidence")
            if (
                not isinstance(evidence, list)
                or not evidence
                or any(not isinstance(ref, str) or not ref.strip() for ref in evidence)
            ):
                receipt_reasons.append("browser-review-invalid-evidence")

            if receipt_reasons:
                stage["state"] = "invalid"
                reasons.extend(receipt_reasons)
            else:
                stage["evidence"] = list(evidence)
                stage["state"] = "accepted" if verdict == "accept" else "rejected"
                if verdict == "reject":
                    reasons.append("browser-review-rejected")

    return {
        "state": "held" if reasons else "ready",
        "browser_review": stage,
        "reasons": reasons,
    }


def browser_box(assessment: Mapping[str, object]) -> bool:
    """Return True only when browser review is accepted or not required."""
    stage = assessment.get("browser_review") if isinstance(assessment, Mapping) else None
    state = stage.get("state") if isinstance(stage, Mapping) else None
    if not isinstance(state, str):
        raise ValueError("assessment must hold browser_review.state")
    return state in ("accepted", "not-required")


def format_browser_note(assessment: Mapping[str, object]) -> str:
    """Return a one-line text for a browser review assessment."""
    stage = assessment.get("browser_review") if isinstance(assessment, dict) else None
    state = stage.get("state") if isinstance(stage, Mapping) else None
    if not isinstance(state, str):
        raise ValueError("assessment must hold browser_review.state")
    note = "browser review " + state
    reasons = assessment.get("reasons")
    if isinstance(reasons, list) and reasons:
        note += " - held: " + ", ".join(reasons)
    return note


def browser_gate(
    piece: Mapping[str, object], receipt: object = None
) -> tuple[bool, str]:
    """Return (allowed, note); allowed only when the assessment state is ready."""
    assessment = assess_browser_review(piece, receipt)
    return assessment["state"] == "ready", format_browser_note(assessment)


def classify_files(files: list[str]) -> list[str]:
    """Return unique classifications inferred from file paths."""
    kinds = set()
    for path in files:
        normalized = path.replace("\\", "/").lower()
        basename = normalized.rsplit("/", 1)[-1]
        suffix = basename.rsplit(".", 1)[-1] if "." in basename else ""
        if suffix in ("html", "htm"):
            kinds.add("page")
        elif suffix in ("css", "scss", "svg", "png", "jpg", "jpeg", "webp",
                        "tsx", "jsx", "vue", "svelte"):
            kinds.add("ui")
        elif suffix in ("md", "txt", "rst") and not any(
            part == "tests" for part in normalized.split("/")[:-1]
        ):
            kinds.add("user-facing-text")
        else:
            kinds.add("backend")
    return sorted(kinds)


def browser_input(record: Mapping[str, object], acceptance: object = None) -> dict[str, object]:
    """Build the browser gate input from queue and ordinary acceptance records."""
    if not isinstance(record, Mapping):
        raise ValueError("record must be a mapping")
    piece_id, files = record.get("id"), record.get("files")
    if not isinstance(piece_id, str) or not piece_id.strip():
        raise ValueError("record.id must be a nonempty string")
    if not isinstance(files, list) or not files or any(
        not isinstance(path, str) or not path.strip() for path in files
    ):
        raise ValueError("record.files must be a nonempty list of nonempty strings")
    digest = acceptance.get("receipt_sha256") if isinstance(acceptance, Mapping) else None
    valid = (
        isinstance(acceptance, Mapping)
        and acceptance.get("status") == "accepted"
        and acceptance.get("id") == piece_id
        and isinstance(digest, str)
        and re.fullmatch(r"[0-9a-fA-F]{64}", digest) is not None
    )
    return {
        "id": piece_id,
        "artifact_sha256": digest if valid else "0" * 64,
        "classifications": classify_files(files),
        "qc_state": "accepted" if valid else "not-accepted",
    }


def browser_gates(
    pieces: list[dict[str, object]], receipts: dict[str, object] | None = None
) -> dict[str, tuple[bool, str]]:
    """Return {piece id: browser_gate(piece, receipt)} in the order of pieces."""
    if not isinstance(pieces, list) or not pieces:
        raise ValueError("pieces must be a nonempty list")
    if receipts is not None and not isinstance(receipts, dict):
        raise ValueError("receipts must be None or a dict")
    seen = set()
    for piece in pieces:
        if not isinstance(piece, dict):
            raise ValueError("each piece must be a dict")
        piece_id = piece.get("id")
        if not isinstance(piece_id, str) or not piece_id.strip():
            raise ValueError("piece.id must be a nonempty string")
        if piece_id in seen:
            raise ValueError("duplicate piece id: " + piece_id)
        seen.add(piece_id)
    return {
        piece["id"]: browser_gate(piece, receipts.get(piece["id"]) if receipts else None)
        for piece in pieces
    }


def browser_summary(gates: dict[str, tuple[bool, str]]) -> str:
    """Return a one-line board text for the result of browser_gates."""
    if not isinstance(gates, dict) or not gates:
        raise ValueError("gates must be a nonempty dict")
    for value in gates.values():
        if (
            not isinstance(value, tuple)
            or len(value) != 2
            or not isinstance(value[0], bool)
            or not isinstance(value[1], str)
        ):
            raise ValueError("each gate must be a tuple of (bool, str)")
    total = len(gates)
    held = [piece_id for piece_id, (allowed, _) in gates.items() if not allowed]
    if not held:
        noun = "piece" if total == 1 else "pieces"
        return "Browser review: all " + str(total) + " " + noun + " may pass"
    return (
        "Browser review: " + str(total - len(held)) + " of " + str(total)
        + " may pass; held: " + ", ".join(held)
    )


def main(argv: list[str] | None = None) -> int:
    """Run the browser gate command."""
    import argparse
    import json
    import sys
    from pathlib import Path

    parser = argparse.ArgumentParser(description="Assess the browser review gate.")
    commands = parser.add_subparsers(dest="command", required=True)
    gate = commands.add_parser("gate", help="assess one piece")
    gate.add_argument("--record", required=True)
    gate.add_argument("--acceptance")
    gate.add_argument("--receipt")
    gate.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args(argv)

    def read_json(path: str | None) -> object:
        if path is None:
            return None
        with Path(path).open(encoding="utf-8-sig") as stream:
            return json.load(stream)

    try:
        record = read_json(args.record)
        try:
            acceptance = read_json(args.acceptance)
        except (OSError, UnicodeError, json.JSONDecodeError):
            acceptance = None
        receipt = read_json(args.receipt)
        if not isinstance(record, Mapping):
            raise ValueError("record must be a mapping")
        piece = browser_input(record, acceptance)
        allowed, note = browser_gate(piece, receipt)
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as error:
        print("browser review input error: " + str(error), file=sys.stderr)
        return 2

    if args.as_json:
        print(json.dumps({"allowed": allowed, "note": note}))
    else:
        print(note)
    return 0 if allowed else 3


if __name__ == "__main__":
    raise SystemExit(main())
