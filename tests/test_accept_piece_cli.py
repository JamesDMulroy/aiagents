"""The queue-facing command validates real review evidence before transition."""
import json,subprocess,sys
import importlib.util
from test_review_acceptance import accepted
from test_accept_piece import transition

def invoke(b):
    return subprocess.run([sys.executable,str(b['bin_dir']/'accept-piece.py'),'--queue',str(b['queue']),'--id','piece','--config',str(b['config'])],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))

def test_cli_accepts_exact_reviewed_bytes(accepted):
    b=accepted;transition(b);q=b['queue'];target=q/'accepted/piece.json';before=target.read_bytes();target.rename(q/'done/piece.json')
    p=invoke(b)
    assert p.returncode==0,p.stderr
    assert json.loads(p.stdout)['status']=='accepted'
    assert target.read_bytes()==before and not (q/'done/piece.json').exists()
    assert json.loads((q/'acceptance/piece.json').read_text())==json.loads(p.stdout)

def test_cli_rejects_stale_evidence_without_moving_record(accepted):
    b=accepted;transition(b);q=b['queue'];(q/'accepted/piece.json').rename(q/'done/piece.json');before=(q/'done/piece.json').read_bytes();b['log'].write_text('unreviewed replacement')
    p=invoke(b)
    assert p.returncode!=0 and p.stderr.strip() and not p.stdout.strip()
    assert (q/'done/piece.json').read_bytes()==before and not (q/'accepted/piece.json').exists()

def test_cli_refusal_is_one_line(accepted):
    b=accepted;transition(b);q=b['queue'];(q/'qc/piece/ACCEPTANCE.json').unlink()
    p=invoke(b)
    assert p.returncode==1
    assert len(p.stderr.splitlines())==1
    assert p.stderr.startswith('accept-piece: refused: ')
    assert 'Traceback' not in p.stderr and 'acceptance receipt' in p.stderr

def test_cli_unexpected_error_keeps_traceback(accepted,monkeypatch,capsys):
    path=accepted['bin_dir']/'accept-piece.py'
    spec=importlib.util.spec_from_file_location('accept_piece_cli_test',path)
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
    def fail(*args,**kwargs): raise ZeroDivisionError('boom')
    monkeypatch.setattr(module,'accept_piece',fail)
    assert module.main(['--queue',str(accepted['queue']),'--id','piece',
                        '--config',str(accepted['config'])])==1
    error=capsys.readouterr().err
    assert 'Traceback' in error and 'boom' in error
