"""Immutable lead acceptance contract; covers: 0.P13."""
import importlib.util
from pathlib import Path
import pytest

def api():
    spec = importlib.util.spec_from_file_location('browser_review_contract', Path.cwd()/'bin/browser-review.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.assess_browser_review

def piece(**changes):
    return {'id':'piece-one','artifact_sha256':'a'*64,'classifications':['ui'],
            'qc_state':'accepted',**changes}

def receipt(**changes):
    return {'piece_id':'piece-one','artifact_sha256':'a'*64,
            'reviewer':'external-browser','verdict':'accept',
            'evidence':['private-review-record'],**changes}

@pytest.mark.parametrize('kind',['page','ui','user-facing-text'])
def test_applicable_work_waits_for_its_own_browser_stage(kind):
    result=api()(piece(classifications=[kind]),None)
    assert result['state']=='held'
    assert result['browser_review']=={'required':True,'state':'missing','evidence':[]}
    assert result['reasons']

def test_matching_review_releases_exact_artifact_even_when_codex_quota_is_out():
    result=api()(piece(codex_quota_available=False),receipt())
    assert result['state']=='ready' and result['reasons']==[]
    assert result['browser_review']=={'required':True,'state':'accepted','evidence':['private-review-record']}

@pytest.mark.parametrize('changes',[{'artifact_sha256':'b'*64},{'piece_id':'other'},
                                   {'reviewer':'codex'},{'evidence':[]}])
def test_stale_wrong_or_unsupported_evidence_does_not_release(changes):
    result=api()(piece(),receipt(**changes))
    assert result['state']=='held' and result['reasons']
    assert result['browser_review']['state']!='accepted'

def test_rejected_review_remains_a_separate_rejected_stage():
    result=api()(piece(),receipt(verdict='reject'))
    assert result['state']=='held'
    assert result['browser_review']['state']=='rejected'

def test_backend_work_has_explicit_not_required_stage():
    result=api()(piece(classifications=['backend']),None)
    assert result['state']=='ready' and result['reasons']==[]
    assert result['browser_review']=={'required':False,'state':'not-required','evidence':[]}

def test_browser_acceptance_cannot_replace_ordinary_qc():
    result=api()(piece(qc_state='pending'),receipt())
    assert result['state']=='held' and 'qc-not-accepted' in result['reasons']

@pytest.mark.parametrize('changes',[{'classifications':['unknown']},{'classifications':[]},
                                   {'artifact_sha256':'not-a-digest'},{'id':''}])
def test_invalid_piece_does_not_silently_bypass_review(changes):
    with pytest.raises(ValueError):api()(piece(**changes),receipt())
