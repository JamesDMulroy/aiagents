"""Real queue commands enforce item linkage for newly admitted work."""
import json,os,pathlib,shutil,subprocess
import pytest
ROOT=pathlib.Path(__file__).resolve().parents[1]
def run_queue(tmp_path,*args):
    env=dict(os.environ,LOCALAPPDATA=str(tmp_path/'local'))
    return subprocess.run([shutil.which('pwsh.exe') or shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(ROOT/'bin/queue.ps1'),*args],capture_output=True,text=True,env=env,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
@pytest.mark.parametrize('item',[None,'','  ',7,['A1'],'../A1'])
def test_import_refuses_missing_or_invalid_item_id(tmp_path,item):
    queue=tmp_path/'queue';piece={'id':'one','run':'Write-Output fixture'}
    if item is not None:piece['itemId']=item
    source=tmp_path/'jobs.jsonl';source.write_text(json.dumps(piece)+'\n')
    result=run_queue(tmp_path,'import','-Queue',str(queue),'-From',str(source))
    assert result.returncode!=0
    assert 'item' in (result.stdout+result.stderr).lower()
    assert not (queue/'pending/one.json').exists()
def test_cli_add_retains_explicit_item_id(tmp_path):
    queue=tmp_path/'queue';result=run_queue(tmp_path,'add','-Queue',str(queue),'-Id','one','-ItemId','0.P12','-Run','Write-Output fixture')
    assert result.returncode==0,result.stdout+result.stderr
    assert json.loads((queue/'pending/one.json').read_text(encoding='utf-8-sig'))['itemId']=='0.P12'
def test_legacy_records_remain_visible_and_unchanged(tmp_path):
    queue=tmp_path/'queue';(queue/'failed').mkdir(parents=True);p=queue/'failed/legacy.json';p.write_text(json.dumps({'id':'legacy','attempts':1,'history':[],'priority':0}));before=p.read_bytes()
    result=run_queue(tmp_path,'status','-Queue',str(queue))
    assert result.returncode==0,result.stdout+result.stderr
    assert p.read_bytes()==before
