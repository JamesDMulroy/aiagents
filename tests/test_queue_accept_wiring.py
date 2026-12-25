"""Actual queue entry point must enforce complete durable review evidence; covers: 0.P4."""
import json, os, shutil, subprocess
import pytest
from test_review_acceptance import accepted

def invoke(b,env=None):
 return subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(b['bin_dir']/'queue.ps1'),'accept','-Queue',str(b['queue']),'-Id','piece'],capture_output=True,text=True,env=env,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))

def test_actual_qc_records_transition_provenance(accepted):
 b=accepted;p=b['queue']/'acceptance/piece.json';assert p.is_file()
 proof=json.loads(p.read_text());assert proof['status']=='accepted'
 assert proof['producer_record_sha256']==b['receipt']['producer_record_sha256']

@pytest.mark.parametrize('legacy_bypass',[False,True])
def test_queue_rejects_changed_log_even_with_accept_text_or_old_override(accepted,legacy_bypass):
 b=accepted;q=b['queue'];(q/'accepted/piece.json').rename(q/'done/piece.json');before=(q/'done/piece.json').read_bytes();b['log'].write_text('unreviewed change')
 env=os.environ.copy()
 if legacy_bypass:env['QUEUE_LEAD_ACCEPT']='1'
 p=invoke(b,env)
 assert p.returncode!=0 and p.stderr.strip()
 assert (q/'done/piece.json').read_bytes()==before and not(q/'accepted/piece.json').exists()
 assert b['receipt_path'].is_file()

def test_missing_receipt_never_accepts_on_verdict_text_alone(accepted):
 b=accepted;q=b['queue'];(q/'accepted/piece.json').rename(q/'done/piece.json');b['receipt_path'].unlink()
 p=invoke(b)
 assert p.returncode!=0 and p.stderr.strip()
 assert (q/'done/piece.json').exists() and not(q/'accepted/piece.json').exists()

def test_qc_retains_receipt_when_acceptance_process_fails(accepted):
 b=accepted;q=b['queue'];(q/'accepted/piece.json').rename(q/'done/piece.json')
 (b['bin_dir']/'accept-piece.py').write_text("import sys\nprint('injected transition failure',file=sys.stderr)\nsys.exit(7)\n")
 p=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(b['bin_dir']/'qc-tick.ps1'),'-Queue',str(q)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert p.returncode==0,p.stderr
 assert 'accept transition failed' in p.stdout
 assert b['receipt_path'].is_file(), 'prepared acceptance authority must survive transition failure'
 assert (q/'done/piece.json').exists() and not(q/'accepted/piece.json').exists()
