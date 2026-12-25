import json
import subprocess
import sys
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[1] / "bin" / "browser-review.py"
DIGEST = "b" * 64


def write_json(path, value, *, bom=False):
    text = json.dumps(value)
    path.write_bytes(("\ufeff" + text if bom else text).encode("utf-8"))
    return path


def run_cli(*args):
    return subprocess.run(
        [sys.executable, str(SCRIPT), "gate", *map(str, args)],
        capture_output=True, text=True, check=False,
    )


def setup_files(tmp_path, files, *, bom=False):
    record = write_json(tmp_path / "r.json", {"id": "p1", "files": files}, bom=bom)
    acceptance = write_json(tmp_path / "a.json", {
        "id": "p1", "producer_record_sha256": "a" * 64,
        "receipt_sha256": DIGEST, "status": "accepted",
    })
    return record, acceptance


def test_backend_record_is_not_required(tmp_path):
    record, acceptance = setup_files(tmp_path, ["bin/x.py"])
    result = run_cli("--record", record, "--acceptance", acceptance)
    assert result.returncode == 0
    assert result.stdout.splitlines() == ["browser review not-required"]


def test_page_requires_receipt_then_accepts_matching_receipt(tmp_path):
    record, acceptance = setup_files(tmp_path, ["site/index.html"], bom=True)
    missing = run_cli("--record", record, "--acceptance", acceptance)
    assert missing.returncode == 3
    assert len(missing.stdout.splitlines()) == 1
    assert "browser-review-missing" in missing.stdout

    receipt = write_json(tmp_path / "b.json", {
        "piece_id": "p1", "artifact_sha256": DIGEST,
        "reviewer": "external-browser", "verdict": "accept",
        "evidence": ["page opened and read"],
    })
    accepted = run_cli("--record", record, "--acceptance", acceptance,
                       "--receipt", receipt)
    assert accepted.returncode == 0
    assert accepted.stdout.splitlines() == ["browser review accepted"]


def test_missing_or_omitted_acceptance_holds_for_qc(tmp_path):
    record, _ = setup_files(tmp_path, ["bin/x.py"])
    missing_file = run_cli("--record", record, "--acceptance", tmp_path / "absent.json")
    omitted = run_cli("--record", record)
    for result in (missing_file, omitted):
        assert result.returncode == 3
        assert "qc-not-accepted" in result.stdout


def test_bad_record_input_is_usage_error(tmp_path):
    absent = run_cli("--record", tmp_path / "absent.json")
    invalid_json = tmp_path / "bad.json"
    invalid_json.write_text("not json", encoding="utf-8")
    malformed_record = write_json(tmp_path / "malformed.json", {"id": "p1", "files": []})
    for result in (absent, run_cli("--record", invalid_json),
                   run_cli("--record", malformed_record)):
        assert result.returncode == 2
        assert len(result.stderr.splitlines()) == 1
        assert result.stdout == ""


def test_json_output_keeps_gate_exit_codes(tmp_path):
    record, acceptance = setup_files(tmp_path, ["site/index.html"])
    blocked = run_cli("--record", record, "--acceptance", acceptance, "--json")
    assert blocked.returncode == 3
    assert json.loads(blocked.stdout) == {
        "allowed": False,
        "note": "browser review missing - held: browser-review-missing",
    }

    record, acceptance = setup_files(tmp_path, ["bin/x.py"])
    allowed = run_cli("--record", record, "--acceptance", acceptance, "--json")
    assert allowed.returncode == 0
    assert json.loads(allowed.stdout) == {"allowed": True, "note": "browser review not-required"}
