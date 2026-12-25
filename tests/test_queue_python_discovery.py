"""Actual queue acceptance launcher chooses one discovered interpreter; covers 0.P17."""
import base64,json,os,shutil,subprocess,sys
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
def quote(value):return "'"+str(value).replace("'","''")+"'"

def test_multiple_discovered_python_applications_use_first_only(tmp_path):
    bin_dir=tmp_path/'bin';bin_dir.mkdir()
    for f in ('owned-command.ps1','owned-command.py','hidden-worker.pyw'):
        shutil.copy2(ROOT/'bin'/f,bin_dir/f)
    shutil.copy2(ROOT/'bin/queue.ps1',bin_dir/'queue.ps1');shutil.copy2(ROOT/'bin/placement.ps1',bin_dir/'placement.ps1')
    queue=tmp_path/'queue';queue.mkdir();local=tmp_path/'local';(local/'AIAgents').mkdir(parents=True)
    (local/'AIAgents/routing.json').write_text(json.dumps({'qc':{}}))
    marker=tmp_path/'invoked.json'
    (bin_dir/'accept-piece.py').write_text('import json,sys\nfrom pathlib import Path\nPath('+repr(str(marker))+').write_text(json.dumps(sys.argv))\n')
    # Discovery seam presents the real interpreter followed by another matching application.
    # The actual queue launches the real child; no launch helper or argument handling is mocked.
    source=r'''function Get-Command {
param($Name,$CommandType,$ErrorAction)
if ($Name -eq 'python.exe') { [pscustomobject]@{Source=PYTHON}; [pscustomobject]@{Source='Z:\nonexistent\python.exe'}; return }
Microsoft.PowerShell.Core\Get-Command @PSBoundParameters
}
& QUEUE accept -Queue ROOT -Id fixture -AllowNonGitAcceptance
'''.replace('PYTHON',quote(sys.executable)).replace('QUEUE',quote(bin_dir/'queue.ps1')).replace('ROOT',quote(queue))
    env=os.environ.copy();env['LOCALAPPDATA']=str(local)
    result=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-EncodedCommand',base64.b64encode(source.encode('utf-16le')).decode()],env=env,capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert result.returncode==0,result.stderr
    args=json.loads(marker.read_text());assert '--allow-non-git' in args and args[args.index('--id')+1]=='fixture'
    assert 'accepted fixture' in result.stdout

from test_review_acceptance import accepted

def test_actual_qc_without_configured_python_uses_one_application(accepted):
    b=accepted;q=b['queue'];(q/'accepted/piece.json').rename(q/'done/piece.json')
    # Reset only synthetic fixture acceptance so a fresh receipt can be created.
    (q/'acceptance/piece.json').unlink()
    cfg=json.loads(b['config'].read_text());cfg['qc'].pop('pythonExecutable');b['config'].write_text(json.dumps(cfg))
    source=r'''function Get-Command {
param($Name,$CommandType,$ErrorAction)
if ($Name -in @('python.exe','python')) { [pscustomobject]@{Source=PYTHON}; [pscustomobject]@{Source='Z:\nonexistent\python.exe'}; return }
Microsoft.PowerShell.Core\Get-Command @PSBoundParameters
}
& QC -Queue ROOT
'''.replace('PYTHON',quote(sys.executable)).replace('QC',quote(b['bin_dir']/'qc-tick.ps1')).replace('ROOT',quote(q))
    result=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-EncodedCommand',base64.b64encode(source.encode('utf-16le')).decode()],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert result.returncode==0,result.stderr
    assert (q/'accepted/piece.json').is_file(),result.stdout+result.stderr
    assert (q/'acceptance/piece.json').is_file()
