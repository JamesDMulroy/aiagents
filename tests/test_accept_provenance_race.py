"""Conflicting provenance appearing during validation cannot become success; covers: 0.P4."""
import pytest
from test_review_acceptance import accepted
from test_accept_piece import transition

def test_final_validation_cannot_skip_new_conflicting_provenance(accepted,monkeypatch):
 b=accepted;m=transition(b);q=b['queue'];(q/'accepted/piece.json').rename(q/'done/piece.json')
 validator=m._trusted_validator();original=validator.validate_review;path=q/'acceptance/piece.json'
 def race(*args,**kwargs):
  result=original(*args,**kwargs)
  if kwargs.get('state')=='accepted':path.write_text('{"status":"conflicting-writer"}')
  return result
 monkeypatch.setattr(validator,'validate_review',race);monkeypatch.setattr(m,'_trusted_validator',lambda:validator)
 with pytest.raises(m.PieceAcceptanceError):m.accept_piece(q,'piece',config_path=b['config'])
 assert path.read_text()=='{"status":"conflicting-writer"}'
 assert (q/'acceptance/.piece.prepared.json').exists()
