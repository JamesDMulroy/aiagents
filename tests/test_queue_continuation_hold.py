"""Actual work-loop evidence failures hold without a launch or retry; covers: 0.P7."""
import json,os,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
@pytest.mark.parametrize('source',['seed','history'])
def test_invalid_continuation_is_held_before_attempt(tmp_path,source):
 q=tmp_path/'queue';(q/'pending').mkdir(parents=True);brief=tmp_path/'brief.md';brief.write_text('One source change.');old=tmp_path/'previous.log';old.write_text('No valid gate footer')
 gate=tmp_path/'gate.ps1';gate.write_text('param($Dir,$Files,$BriefFile,$To,$Model,$Effort,$Check,$Session,[switch]$Doc)\nSet-Content -LiteralPath (Join-Path $Dir "launched.txt") "unexpected";exit 0')
 p={'id':'sample','itemId':'0.P7','to':'cj','model':'gpt-6-luna','effort':'medium','dir':str(tmp_path),'files':['source.txt'],'check':'fixture check','briefFile':str(brief),'priority':0,'seq':1,'attempts':0,'maxAttempts':1,'step':0,'pin':True,'notes':[],'history':[]}
 if source=='seed':p['resumeFrom']={'to':'cj','log':str(old)}
 else:p['history']=[{'to':'cj','model':'gpt-6-luna','rc':0,'log':str(old)}]
 (q/'pending/sample.json').write_text(json.dumps(p));local=tmp_path/'local';local.mkdir()
 run=subprocess.run([shutil.which('pwsh.exe') or shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(ROOT/'bin/queue.ps1'),'work','-Queue',str(q),'-Slot','fixture','-Gate',str(gate)],capture_output=True,text=True,env=dict(os.environ,LOCALAPPDATA=str(local)),creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert run.returncode==0,run.stdout+run.stderr
 if source=='history':
  # A past attempt whose log has no gate footer has no session to resume: the piece starts fresh.
  assert (tmp_path/'launched.txt').exists() and not (q/'held/sample.json').exists(),run.stdout+run.stderr
  return
 assert not (tmp_path/'launched.txt').exists()
 assert (q/'held/sample.json').is_file(),run.stdout+run.stderr
 held=json.loads((q/'held/sample.json').read_text(encoding='utf-8-sig'));assert held['attempts']==0 and held['history']==p['history']
 assert not (q/'pending/sample.json').exists() and not (q/'failed/sample.json').exists()
 assert 'session' in held['routingError'].lower()
