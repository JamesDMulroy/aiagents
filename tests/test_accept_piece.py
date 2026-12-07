"""Acceptance transitions must preserve the exact reviewed producer bytes."""
import importlib.util
import json
from pathlib import Path
import shutil
import pytest
from test_review_acceptance import accepted

ROOT=Path(__file__).resolve().parents[1]

def transition(b):
    candidate=ROOT/'bin/accept-piece.py'
    assert candidate.is_file(), 'accept-piece.py is not implemented'
    target=b['bin_dir']/candidate.name;shutil.copy2(candidate,target)
    spec=importlib.util.spec_from_file_location('accept_piece_fixture',target)
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    return module

def test_accept_preserves_bytes_and_is_idempotent(accepted):
    b=accepted;m=transition(b);q=b['queue'];old=q/'accepted/piece.json';data=old.read_bytes();old.rename(q/'done/piece.json')
    first=m.accept_piece(q,'piece',config_path=b['config'])
    assert not (q/'done/piece.json').exists()
    assert old.read_bytes()==data
    assert first['producer_record_sha256']==b['receipt']['producer_record_sha256']
    assert first['receipt_sha256'] and first['status']=='accepted'
    second=m.accept_piece(q,'piece',config_path=b['config'])
    assert first==second
    assert json.loads((q/'acceptance/piece.json').read_text())==first

def test_stale_evidence_never_moves_producer(accepted):
    b=accepted;m=transition(b);q=b['queue'];(q/'accepted/piece.json').rename(q/'done/piece.json');before=(q/'done/piece.json').read_bytes();b['log'].write_text('unreviewed replacement')
    acceptance_before=(q/'acceptance/piece.json').read_bytes()
    with pytest.raises(Exception):m.accept_piece(q,'piece',config_path=b['config'])
    assert (q/'done/piece.json').read_bytes()==before
    assert not (q/'accepted/piece.json').exists()
    assert (q/'acceptance/piece.json').read_bytes()==acceptance_before

def test_existing_destination_is_never_overwritten(accepted):
    b=accepted;m=transition(b);q=b['queue'];data=(q/'accepted/piece.json').read_bytes();(q/'done/piece.json').write_bytes(data)
    with pytest.raises(Exception):m.accept_piece(q,'piece',config_path=b['config'])
    assert (q/'accepted/piece.json').read_bytes()==data
    assert (q/'done/piece.json').read_bytes()==data


def test_interrupted_link_move_recovers_only_owned_intent(accepted,monkeypatch):
    b=accepted;m=transition(b);q=b['queue'];done=q/'done/piece.json';target=q/'accepted/piece.json';target.rename(done)
    original=Path.unlink
    def fail_done(path,*args,**kwargs):
        if path==done:raise OSError('injected interruption after destination link')
        return original(path,*args,**kwargs)
    with monkeypatch.context() as patch:
        patch.setattr(Path,'unlink',fail_done)
        with pytest.raises(Exception):m.accept_piece(q,'piece',config_path=b['config'])
    assert done.exists() and target.exists() and done.samefile(target)
    result=m.accept_piece(q,'piece',config_path=b['config'])
    assert result['status']=='accepted' and not done.exists()


def test_conflicting_provenance_is_rejected_before_move(accepted):
    b=accepted;m=transition(b);q=b['queue'];target=q/'accepted/piece.json';done=q/'done/piece.json';target.rename(done)
    (q/'acceptance').mkdir(exist_ok=True);provenance=q/'acceptance/piece.json';provenance.write_text('{"status":"conflicting"}')
    with pytest.raises(Exception):m.accept_piece(q,'piece',config_path=b['config'])
    assert done.exists() and not target.exists()
    assert provenance.read_text()=='{"status":"conflicting"}'


def test_intent_left_by_an_abandoned_attempt_gives_way_to_a_new_valid_review(accepted):
    # An attempt that stopped before the move leaves its intent behind. A later review has a new receipt;
    # with no accepted record and no provenance the old intent authorizes nothing and must not block.
    b=accepted;m=transition(b);q=b['queue'];target=q/'accepted/piece.json';done=q/'done/piece.json';target.rename(done)
    (q/'acceptance/piece.json').unlink()
    intent=q/'acceptance/.piece.prepared.json'
    intent.write_text(json.dumps({'id':'piece','producer_record_sha256':'0'*64,'receipt_sha256':'1'*64,'status':'accepted'}))
    result=m.accept_piece(q,'piece',config_path=b['config'])
    assert result['status']=='accepted' and target.exists() and not done.exists()
    assert not intent.exists()
    assert json.loads((q/'acceptance/piece.json').read_text())==result


def test_stale_intent_never_overrides_an_accepted_record(accepted):
    # Once the accepted name exists, an intent that does not match the evidence still refuses.
    b=accepted;m=transition(b);q=b['queue'];target=q/'accepted/piece.json';data=target.read_bytes()
    (q/'acceptance/piece.json').unlink()
    intent=q/'acceptance/.piece.prepared.json';stale=json.dumps({'id':'piece','producer_record_sha256':'0'*64,'receipt_sha256':'1'*64,'status':'accepted'})
    intent.write_text(stale)
    with pytest.raises(Exception):m.accept_piece(q,'piece',config_path=b['config'])
    assert target.read_bytes()==data and intent.read_text()==stale
    assert not (q/'acceptance/piece.json').exists()
