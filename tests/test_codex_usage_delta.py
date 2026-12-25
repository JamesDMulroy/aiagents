"""Resumed Codex usage is a session total, not this invocation's usage."""
import json,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]

def probe(tmp_path,lines,current,require_usage=False,after_offset=0):
    transcript=tmp_path/'session.jsonl';transcript.write_text('\n'.join(json.dumps(x,ensure_ascii=False) for x in lines),encoding='utf-8',newline='\n')
    script=tmp_path/'probe.ps1'
    script.write_text('''param($Helper,$Transcript,$Current,$RequireUsage,$AfterOffset)
$ErrorActionPreference='Stop'
. $Helper
try {
 $baselineArgs=@{TranscriptPath=$Transcript}
 if($RequireUsage -eq 'yes'){$baselineArgs.RequireUsage=$true;$baselineArgs.AfterByteOffset=[long]$AfterOffset}
 $baseline=Get-CodexUsageBaseline @baselineArgs
 $delta=Get-CodexUsageDelta -Baseline $baseline -Current ($Current|ConvertFrom-Json)
 @{delta=$delta;error=$null}|ConvertTo-Json -Compress -Depth 5
} catch { @{error=$_.Exception.Message}|ConvertTo-Json -Compress }
''')
    p=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script),str(ROOT/'bin/codex-usage.ps1'),str(transcript),json.dumps(current),'yes' if require_usage else 'no',str(after_offset)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert p.returncode==0,p.stderr
    return json.loads(p.stdout)

def usage(i,c,o,r):return dict(input_tokens=i,cached_input_tokens=c,output_tokens=o,reasoning_output_tokens=r,total_tokens=i+o)
def event(u):return {'type':'event_msg','payload':{'type':'token_count','info':{'total_token_usage':u,'last_token_usage':usage(1,0,1,0)}}}

def test_resume_counts_only_new_usage_and_reasoning_once(tmp_path):
    result=probe(tmp_path,[event(usage(100,80,10,4)),event(usage(498344,461440,4503,792)),{'type':'response_item','payload':{'type':'message'}}],usage(896028,847360,7349,1719))
    assert result['error'] is None
    assert result['delta']=={'in':397684,'cached':385920,'out':2846,'reasoning':927,'total':400530}

def test_fresh_session_has_zero_baseline(tmp_path):
    result=probe(tmp_path,[{'type':'session_meta','payload':{'id':'fixture'}}],usage(120,100,30,8))
    assert result['delta']=={'in':120,'cached':100,'out':30,'reasoning':8,'total':150}

def test_repeated_terminal_usage_has_zero_delta(tmp_path):
    u=usage(120,100,30,8)
    result=probe(tmp_path,[event(u)],u)
    assert result['delta']=={'in':0,'cached':0,'out':0,'reasoning':0,'total':0}

def test_counter_regression_is_visible_error(tmp_path):
    result=probe(tmp_path,[event(usage(120,100,30,8))],usage(100,90,25,7))
    assert result['error'],'A reset or wrong-session counter must not silently undercount'

def test_post_run_requires_observed_usage(tmp_path):
    result=probe(tmp_path,[{'type':'session_meta','payload':{'id':'fixture'}}],usage(120,100,30,8),True)
    assert result['error'],'Missing usage is unknown, not measured zero'
    assert 'parameter name' not in result['error'].lower()

def test_prelaunch_usage_does_not_satisfy_post_run_observation(tmp_path):
    first=event(usage(120,100,30,8))
    offset=len((json.dumps(first,ensure_ascii=False)+'\n').encode('utf-8'))
    result=probe(tmp_path,[first,{'type':'response_item','payload':{'type':'message'}}],usage(120,100,30,8),True,offset)
    assert result['error'],'A prelaunch token event cannot prove zero usage for the new invocation'
    assert 'parameter name' not in result['error'].lower()

def test_post_run_byte_offset_preserves_unicode_boundary(tmp_path):
    prefix=[{'type':'session_meta','payload':{'id':'fixture','note':'λ漢'}},event(usage(120,100,30,8))]
    offset=len(('\n'.join(json.dumps(x,ensure_ascii=False) for x in prefix)+'\n').encode('utf-8'))
    current=usage(150,120,40,10)
    result=probe(tmp_path,prefix+[event(current)],current,True,offset)
    assert result['error'] is None
    assert result['delta']['total']==0
