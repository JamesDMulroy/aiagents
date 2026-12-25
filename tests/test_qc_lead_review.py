"""Lead-only pieces are never sent to a worker, never skipped silently, and are
accepted only from a named lead reviewer's verdict bound to the reviewed evidence."""
import hashlib
import json
import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FLAGS = getattr(subprocess, 'CREATE_NO_WINDOW', 0)

QUEUE_STUB = '''param($Command,$Queue,$Id,[switch]$Full,$Note,[switch]$AllowNonGitAcceptance)
if($Command -eq 'pack'){Get-Content -Raw (Join-Path (Split-Path $Queue) "$Id.txt")}else{Add-Content (Join-Path $Queue 'transitions.txt') "$Command $Id"}
'''
PIECE_STUB = '''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
Add-Content (Join-Path (Split-Path (Split-Path (Split-Path $Dir))) 'worker-calls.txt') $Dir
Set-Content (Join-Path $Dir 'VERDICT.txt') "ACCEPT`nWorker reviewed it."
exit 0
'''


def make_fixture(tmp_path: Path, reviewers: list[str] | None = None, workers: tuple[str, ...] = ('stub',),
                 lead_only: str | None = 'checkout') -> dict[str, Path]:
    bin_dir = tmp_path / 'bin'
    bin_dir.mkdir()
    shutil.copy2(ROOT / 'bin/qc-tick.ps1', bin_dir / 'qc-tick.ps1')
    for helper in ('owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw'):
        shutil.copy2(Path(__file__).resolve().parents[1]/'bin'/helper, bin_dir/helper)
    (bin_dir / 'queue.ps1').write_text(QUEUE_STUB)
    (bin_dir / 'piece.ps1').write_text(PIECE_STUB)
    queue = tmp_path / 'queue'
    (queue / 'done').mkdir(parents=True)
    for piece_id, name in (('guarded', 'checkout_total.py'), ('plain', 'notes.md')):
        (tmp_path / f'{piece_id}.txt').write_text(f'pack for {piece_id}', encoding='utf-8')
        (queue / 'done' / f'{piece_id}.json').write_text(json.dumps({'id': piece_id, 'dir': str(tmp_path), 'files': [name]}))
    local = tmp_path / 'local' / 'AIAgents'
    local.mkdir(parents=True)
    qc: dict[str, object] = {'to': list(workers), 'model': 'fixture', 'effort': 'low', 'rules': []}
    if reviewers is not None:
        qc['leadReviewers'] = reviewers
    routing: dict[str, object] = {'qc': qc}
    if lead_only is not None:
        routing['leadOnly'] = lead_only
    (local / 'routing.json').write_text(json.dumps(routing))
    lead_dir = tmp_path / 'lead'
    lead_dir.mkdir()
    return {'bin': bin_dir, 'queue': queue, 'local': local.parent, 'lead': lead_dir, 'root': tmp_path}


def run_tick(fixture: dict[str, Path], *extra: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File', str(fixture['bin'] / 'qc-tick.ps1'),
         '-Queue', str(fixture['queue']), *extra],
        env={**os.environ, 'LOCALAPPDATA': str(fixture['local'])}, capture_output=True, text=True, creationflags=FLAGS)


def transitions(fixture: dict[str, Path]) -> list[str]:
    path = fixture['queue'] / 'transitions.txt'
    return path.read_text().split('\n')[:-1] if path.exists() else []


def prepare(fixture: dict[str, Path]) -> str:
    result = run_tick(fixture, '-LeadPrepare', '-LeadDir', str(fixture['lead']))
    assert result.returncode == 0, result.stderr + result.stdout
    evidence = fixture['lead'] / 'guarded.evidence.md'
    assert evidence.exists(), result.stdout
    digest = hashlib.sha256(evidence.read_bytes()).hexdigest()
    assert f'lead review prepared: guarded evidence_sha256={digest}' in result.stdout
    return digest


def write_verdict(fixture: dict[str, Path], word: str, digest: str) -> None:
    (fixture['lead'] / 'guarded.verdict.txt').write_text(f'{word}\nMoney handling checked line by line.\n{digest}\n', encoding='utf-8')


def record(fixture: dict[str, Path], reviewer: str = 'lead-a') -> subprocess.CompletedProcess[str]:
    return run_tick(fixture, '-LeadRecord', '-LeadDir', str(fixture['lead']), '-LeadReviewer', reviewer)


def test_normal_run_reports_waiting_lead_pieces_and_never_sends_them_to_a_worker(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    result = run_tick(fixture)
    assert result.returncode == 0, result.stderr
    assert 'LEAD REVIEW REQUIRED: 1 piece(s) | oldest' in result.stdout
    assert transitions(fixture) == ['accept plain']
    calls = (fixture['root'] / 'worker-calls.txt').read_text()
    assert 'guarded' not in calls and 'plain' in calls


def test_prepare_writes_evidence_and_changes_nothing(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    prepare(fixture)
    assert transitions(fixture) == []
    assert not (fixture['root'] / 'worker-calls.txt').exists()
    assert not (fixture['queue'] / 'qc' / 'guarded' / 'ACCEPTANCE.json').exists()


def test_record_accepts_a_bound_verdict_from_a_listed_reviewer(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    digest = prepare(fixture)
    write_verdict(fixture, 'ACCEPT', digest)
    result = record(fixture)
    assert result.returncode == 0, result.stderr + result.stdout
    assert transitions(fixture) == ['accept guarded']
    assert not (fixture['root'] / 'worker-calls.txt').exists()
    work = fixture['queue'] / 'qc' / 'guarded'
    receipt = json.loads((work / 'ACCEPTANCE.json').read_text(encoding='utf-8-sig'))
    assert receipt['reviewer'] == 'lead-a' and receipt['reviewer_class'] == 'lead'
    assert receipt['evidence_sha256'] == digest
    assert receipt['verdict_sha256'] == hashlib.sha256((work / 'VERDICT.txt').read_bytes()).hexdigest()


def test_record_rejects_with_the_reviewers_reason(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    write_verdict(fixture, 'REJECT', prepare(fixture))
    result = record(fixture)
    assert result.returncode == 0, result.stderr + result.stdout
    assert transitions(fixture) == ['reject guarded']
    assert not (fixture['queue'] / 'qc' / 'guarded' / 'ACCEPTANCE.json').exists()


def test_record_refuses_a_verdict_for_other_evidence(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    prepare(fixture)
    write_verdict(fixture, 'ACCEPT', 'a' * 64)
    result = record(fixture)
    assert 'guarded: lead verdict is for different evidence' in result.stdout
    assert transitions(fixture) == []


def test_record_refuses_when_the_piece_changed_after_the_review(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    write_verdict(fixture, 'ACCEPT', prepare(fixture))
    (fixture['root'] / 'guarded.txt').write_text('changed after review', encoding='utf-8')
    result = record(fixture)
    assert 'guarded: lead verdict is for different evidence' in result.stdout
    assert transitions(fixture) == []
    assert not (fixture['queue'] / 'qc' / 'guarded' / 'ACCEPTANCE.json').exists()


def test_record_refuses_an_unlisted_or_missing_reviewer(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    write_verdict(fixture, 'ACCEPT', prepare(fixture))
    for result in (record(fixture, 'worker-b'), run_tick(fixture, '-LeadRecord', '-LeadDir', str(fixture['lead']))):
        assert result.returncode == 2, result.stdout
        assert 'qc.leadReviewers' in result.stdout
    assert transitions(fixture) == []


def test_record_refuses_when_no_reviewers_are_configured(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, None)
    write_verdict(fixture, 'ACCEPT', prepare(fixture))
    result = record(fixture)
    assert result.returncode == 2 and 'qc.leadReviewers' in result.stdout
    assert transitions(fixture) == []


def test_record_refuses_a_malformed_verdict(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    digest = prepare(fixture)
    (fixture['lead'] / 'guarded.verdict.txt').write_text(f'MAYBE\nNot sure.\n{digest}\n', encoding='utf-8')
    result = record(fixture)
    assert 'guarded: lead verdict is invalid' in result.stdout
    assert transitions(fixture) == []


def test_no_lead_only_pattern_stops_the_run_and_reviews_nothing(tmp_path: Path) -> None:
    for number, pattern in enumerate((None, '', '  ')):
        root = tmp_path / str(number)
        root.mkdir()
        fixture = make_fixture(root, ['lead-a'], lead_only=pattern)
        result = run_tick(fixture)
        assert result.returncode == 2, result.stdout
        assert 'no lead-only file pattern set' in result.stdout
        assert transitions(fixture) == []
        assert not (fixture['root'] / 'worker-calls.txt').exists()


def test_lead_route_works_and_is_reported_when_no_worker_reviewer_is_set(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'], workers=())
    normal = run_tick(fixture)
    assert normal.returncode == 0, normal.stderr
    assert 'no QC reviewer set' in normal.stdout
    assert 'LEAD REVIEW REQUIRED: 1 piece(s) | oldest' in normal.stdout
    assert transitions(fixture) == []
    assert record(fixture, 'worker-b').returncode == 2
    write_verdict(fixture, 'ACCEPT', prepare(fixture))
    result = record(fixture)
    assert result.returncode == 0, result.stderr + result.stdout
    assert transitions(fixture) == ['accept guarded']
    assert not (fixture['root'] / 'worker-calls.txt').exists()


def test_reviewer_name_must_match_exactly_and_blank_names_never_count(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a', ' '])
    write_verdict(fixture, 'ACCEPT', prepare(fixture))
    for name in ('LEAD-A', ' '):
        result = record(fixture, name)
        assert result.returncode == 2, result.stdout
    assert transitions(fixture) == []


def test_recorded_verdict_holds_the_checked_lines_only(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    digest = prepare(fixture)
    (fixture['lead'] / 'guarded.verdict.txt').write_text(
        f'ACCEPT\nMoney handling checked line by line.\n{digest.upper()}\nextra line\n', encoding='utf-8')
    assert record(fixture).returncode == 0
    recorded = (fixture['queue'] / 'qc' / 'guarded' / 'VERDICT.txt').read_text(encoding='utf-8-sig').split()
    assert recorded[0] == 'ACCEPT' and recorded[-1] == digest and 'extra' not in recorded


def test_a_piece_id_that_is_not_a_plain_name_is_skipped(tmp_path: Path) -> None:
    fixture = make_fixture(tmp_path, ['lead-a'])
    (fixture['queue'] / 'done' / 'odd.json').write_text(json.dumps({'id': '..\\odd', 'dir': str(tmp_path), 'files': ['checkout_x.py']}))
    result = run_tick(fixture, '-LeadPrepare', '-LeadDir', str(fixture['lead']))
    assert 'piece id is not a plain name' in result.stdout
    assert sorted(path.name for path in fixture['lead'].iterdir()) == ['guarded.evidence.md']
    assert not (fixture['root'] / 'odd.evidence.md').exists()
