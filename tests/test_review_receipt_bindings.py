"""Stored review bindings must match current authoritative inputs before use."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]


def load():
    path = ROOT / 'bin/review-receipt.py'
    assert path.is_file(), 'review-receipt.py is not implemented'
    spec = importlib.util.spec_from_file_location('review_receipt', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def digest(data):
    return hashlib.sha256(data).hexdigest()


@pytest.fixture
def bound(tmp_path):
    queue = tmp_path / 'queue'
    work = queue / 'qc/piece'
    work.mkdir(parents=True)
    (queue / 'done').mkdir()
    record = queue / 'done/piece.json'
    record.write_text(json.dumps({'id': 'piece', 'dir': str(tmp_path), 'files': ['source.txt']}), encoding='utf-8-sig')
    config = tmp_path / 'routing.json'
    rule = tmp_path / 'r\u00e8gle.md'
    rule.write_text('complete configured rule\n', encoding='utf-8')
    config.write_text(json.dumps({'qc': {'rules': [rule.name, '', None]}}), encoding='utf-8')
    evidence = work / 'EVIDENCE.md'
    evidence.write_text('complete immutable review evidence\n', encoding='utf-8')
    verdict = work / 'VERDICT.txt'
    verdict.write_text('ACCEPT\nConcrete reviewed reason.\n', encoding='utf-8-sig')
    rules = [{'path': str(rule.resolve()), 'sha256': digest(rule.read_bytes())}]
    receipt = {'schema_version': 1, 'piece_id': 'piece', 'queue': str(queue.resolve()),
        'producer_record_sha256': digest(record.read_bytes()),
        'config': str(config.resolve()), 'config_sha256': digest(config.read_bytes()),
        'evidence_sha256': digest(evidence.read_bytes()),
        'verdict_sha256': digest(verdict.read_bytes()), 'rules': rules,
        'rules_sha256': digest(json.dumps(rules, ensure_ascii=False, separators=(',', ':')).encode()),
        'pack_sha256': digest(b'complete pack'), 'reviewed_git': None,
        'git_repo': None, 'review_state_script': None, 'review_state_sha256': None}
    receipt_path = work / 'ACCEPTANCE.json'

    def save():
        receipt_path.write_text(json.dumps(receipt), encoding='utf-8-sig')

    save()
    return locals()


@pytest.mark.parametrize('state', ['done', 'accepted'])
def test_bindings_accept_exact_bytes_without_mutation(bound, state):
    b = bound
    if state == 'accepted':
        (b['queue'] / state).mkdir()
        b['record'].rename(b['queue'] / state / 'piece.json')
    before = {str(p): p.read_bytes() for p in b['tmp_path'].rglob('*') if p.is_file()}
    result = load().validate_bindings(b['queue'], 'piece', state=state, config_path=b['config'])
    assert result == b['receipt']
    assert before == {str(p): p.read_bytes() for p in b['tmp_path'].rglob('*') if p.is_file()}


@pytest.mark.parametrize('mutation', ['schema', 'piece', 'queue', 'record', 'evidence', 'verdict',
    'reject_rehashed', 'blank_reason_rehashed', 'config', 'config_path', 'rule', 'rule_missing',
    'rules_removed', 'rules_reordered', 'rules_digest', 'receipt_missing', 'receipt_malformed',
    'record_id_rehashed', 'invalid_state', 'unsafe_id', 'missing_binding'])
def test_bindings_reject_changed_or_incomplete_inputs(bound, mutation):
    b = bound; receipt = b['receipt']; state = 'done'; ident = 'piece'
    if mutation == 'schema': receipt['schema_version'] = 99
    elif mutation == 'piece': receipt['piece_id'] = 'other'
    elif mutation == 'queue': receipt['queue'] = str(b['tmp_path'])
    elif mutation in ['record', 'evidence', 'verdict', 'config', 'rule']:
        with b[mutation].open('ab') as stream: stream.write(b'changed')
    elif mutation == 'config_path':
        other = b['tmp_path'] / 'other.json'; other.write_bytes(b['config'].read_bytes()); receipt['config'] = str(other)
    elif mutation == 'rule_missing': b['rule'].unlink()
    elif mutation == 'rules_removed': receipt['rules'] = []; receipt['rules_sha256'] = digest(b'[]')
    elif mutation == 'rules_reordered': receipt['rules'] = receipt['rules'] * 2
    elif mutation == 'rules_digest': receipt['rules_sha256'] = '0' * 64
    elif mutation == 'record_id_rehashed':
        b['record'].write_text('{"id":"other"}'); receipt['producer_record_sha256'] = digest(b['record'].read_bytes())
    elif mutation in ['reject_rehashed', 'blank_reason_rehashed']:
        b['verdict'].write_text('REJECT\nreason' if mutation == 'reject_rehashed' else 'ACCEPT\n  \n'); receipt['verdict_sha256'] = digest(b['verdict'].read_bytes())
    elif mutation == 'invalid_state': state = 'running'
    elif mutation == 'unsafe_id': ident = '../piece'
    elif mutation == 'missing_binding': del receipt['producer_record_sha256']
    b['save']()
    if mutation == 'receipt_missing': b['receipt_path'].unlink()
    elif mutation == 'receipt_malformed': b['receipt_path'].write_text('{')
    module = load()
    with pytest.raises(module.ReceiptError):
        module.validate_bindings(b['queue'], ident, state=state, config_path=b['config'])


def test_receipt_cannot_redirect_evidence_away_from_qc_directory(bound):
    b = bound
    copy = b['tmp_path'] / 'unrelated-evidence.md'
    copy.write_bytes(b['evidence'].read_bytes())
    b['receipt']['evidence'] = str(copy)
    b['save']()
    b['evidence'].write_text('Actual QC evidence changed')
    module = load()
    with pytest.raises(module.ReceiptError):
        module.validate_bindings(b['queue'], 'piece', config_path=b['config'])

def rehash(receipt):
    receipt['rules_sha256'] = digest(json.dumps(receipt['rules'], ensure_ascii=False, separators=(',', ':')).encode())


@pytest.mark.skipif(os.path.normcase('A') == 'A', reason='file names are case sensitive here')
def test_a_rule_path_that_differs_only_by_letter_case_is_the_same_rule(bound):
    b = bound
    b['receipt']['rules'][0]['path'] = b['receipt']['rules'][0]['path'].swapcase()
    rehash(b['receipt']); b['save']()
    assert load().validate_bindings(b['queue'], 'piece', config_path=b['config']) == b['receipt']


@pytest.mark.parametrize('mutation', ['other_file_same_bytes', 'wrong_bytes', 'extra_field', 'path_not_text', 'entry_not_object'])
def test_a_rehashed_receipt_with_a_different_rule_is_rejected(bound, mutation):
    b = bound; entry = b['receipt']['rules'][0]
    if mutation == 'other_file_same_bytes':
        other = b['tmp_path'] / 'other.md'; other.write_bytes(b['rule'].read_bytes()); entry['path'] = str(other.resolve())
    elif mutation == 'wrong_bytes': entry['sha256'] = digest(b'other rule')
    elif mutation == 'extra_field': entry['note'] = 'x'
    elif mutation == 'path_not_text': entry['path'] = 7
    elif mutation == 'entry_not_object': b['receipt']['rules'][0] = entry['path']
    rehash(b['receipt']); b['save']()
    module = load()
    with pytest.raises(module.ReceiptError):
        module.validate_bindings(b['queue'], 'piece', config_path=b['config'])
