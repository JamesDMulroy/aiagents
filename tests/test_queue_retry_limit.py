"""QC cannot silently expand an owner's declared attempt allowance; covers 0.P19."""
import json,os,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
@pytest.mark.parametrize('attempts,maximum,target',[(1,1,'failed'),(3,3,'failed'),(1,2,'pending')])
def test_reject_preserves_limit_and_history(tmp_path,attempts,maximum,target):
 q=tmp_path/'queue';(q/'done').mkdir(parents=True)
 record={'id':'fixture','itemId':'0.P19','attempts':attempts,'maxAttempts':maximum,'notes':[],'history':[{'rc':0,'log':'preserved-evidence.log'}],'seq':1,'step':0}
 (q/'done/fixture.json').write_text(json.dumps(record))
 result=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(ROOT/'bin/queue.ps1'),'reject','-Queue',str(q),'-Id','fixture','-Note','Specific review finding'],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert result.returncode==0,result.stderr
 assert (q/target/'fixture.json').is_file(),result.stdout
 after=json.loads((q/target/'fixture.json').read_text(encoding='utf-8-sig'))
 assert after['maxAttempts']==maximum and after['attempts']==attempts
 assert after['history']==record['history'] and after['notes']==['Specific review finding']
 assert not (q/'done/fixture.json').exists()
 assert not (q/('pending' if target=='failed' else 'failed')/'fixture.json').exists()
