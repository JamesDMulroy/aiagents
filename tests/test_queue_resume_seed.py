"""A new scoped piece can resume an evidenced prior session without a custom run."""
import json
from test_queue_resume_feedback import invoke

def observed(path):return json.loads((path/'observed.json').read_text(encoding='utf-8-sig'))
def test_first_piece_uses_explicit_evidenced_session_seed(tmp_path):
 result,p=invoke(tmp_path,seed=True);assert result['rc']==0
 assert observed(p)['session']=='22222222-2222-4222-8222-222222222222'
def test_foreign_account_seed_is_not_resumed(tmp_path):
 result,p=invoke(tmp_path,seed=True,seed_account='cf');assert result['rc']==0
 assert not observed(p)['session']
def test_bad_seed_evidence_holds_before_launch(tmp_path):
 result,p=invoke(tmp_path,seed=True,bad_seed=True)
 assert 'session' in result['error'].lower() and not (p/'observed.json').exists()
def test_actual_attempt_history_supersedes_seed(tmp_path):
 result,p=invoke(tmp_path,seed=True,history=True,notes=True);assert result['rc']==0
 assert observed(p)['session']=='11111111-1111-4111-8111-111111111111'
 assert 'Correct the third repair round.' in observed(p)['brief']

def test_seed_cannot_hide_broken_actual_attempt_evidence(tmp_path):
 result,p=invoke(tmp_path,seed=True,history=True,missing=True)
 assert 'session' in result['error'].lower() and not (p/'observed.json').exists()
def test_malformed_seed_holds_instead_of_starting_fresh(tmp_path):
 result,p=invoke(tmp_path,seed=True,seed_account='')
 assert 'session' in result['error'].lower() and not (p/'observed.json').exists()
