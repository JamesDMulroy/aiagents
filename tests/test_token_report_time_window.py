"""ISO timestamp cutoffs must select the same instants in both ledgers."""
import json, os, shutil, subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]

def test_iso_cutoff_does_not_reinterpret_deserialized_utc_as_local(tmp_path):
    usage=tmp_path/'usage.jsonl'; pieces=tmp_path/'pieces.jsonl'
    usage.write_text('\n'.join(json.dumps({'at':at,'source':'piece','agent':'fixture','model':'m','job':job,'in':100,'cached':80,'out':5,'total':105,'result':'pass'}) for at,job in [('2026-11-28T17:00:00Z','before'),('2026-11-28T19:00:00Z','after')]))
    pieces.write_text(json.dumps({'at':'2026-11-28T09:00:00-08:00','to':'fixture','model':'m','session':'piece-before','tokens':10,'result':'pass'}))
    p=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(ROOT/'bin/token-report.ps1'),'-Since','2026-11-28T18:00:00Z','-Ledger',str(usage),'-PieceLedger',str(pieces),'-Json'],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert p.returncode==0,p.stderr
    total=next(row for row in json.loads(p.stdout) if row['agent']=='ALL')
    assert total['runs']==1, total
    assert total['in']==100 and total['cached']==80 and total['total']==105
