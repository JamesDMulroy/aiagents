"""QC binds the Git state the reviewer saw into its acceptance receipt."""
import json
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

ROOT = Path(__file__).resolve().parents[1]


@pytest.mark.parametrize('mutation', ['none', 'head', 'branch', 'index', 'record', 'non_git', 'bom'])
def test_qc_receipt_binds_reviewed_git_state(tmp_path, mutation):
    project = tmp_path / 'project'
    project.mkdir()

    def git(*args):
        p = subprocess.run([shutil.which('git'), '-C', str(project), *args],
                           capture_output=True, text=True,
                           creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
        assert p.returncode == 0, p.stderr
        return p.stdout.strip()

    git('init', '-b', 'main')
    git('config', 'user.name', 'Fixture')
    git('config', 'user.email', 'fixture@example.invalid')
    (project / 'source.txt').write_text('reviewed source', encoding='utf-8')
    (project / 'other.txt').write_text('unrelated source', encoding='utf-8')
    git('add', '.')
    git('commit', '-m', 'fixture')
    original_head = git('rev-parse', 'HEAD')
    if mutation == 'non_git':
        (project / '.git').rename(project / '.git-fixture')
    bin_dir = tmp_path / 'bin'
    bin_dir.mkdir()
    for name in ['qc-tick.ps1', 'review-state.py', 'owned-command.ps1', 'owned-command.py', 'hidden-worker.pyw']:
        shutil.copy2(ROOT / 'bin' / name, bin_dir / name)
    queue = tmp_path / 'queue'
    (queue / 'done').mkdir(parents=True)
    (queue / 'done/piece.json').write_text(json.dumps({
        'id': 'piece', 'dir': str(project), 'files': ['source.txt']}),
        encoding='utf-8-sig' if mutation == 'bom' else 'utf-8')
    original_record_hash = hashlib.sha256((queue / 'done/piece.json').read_bytes()).hexdigest()
    cfg = tmp_path / 'local/AIAgents'
    cfg.mkdir(parents=True)
    (cfg / 'routing.json').write_text(json.dumps({
        'qc': {'to': ['fixture'], 'model': 'fixture', 'effort': 'low',
               'rules': [], 'pythonExecutable': sys.executable}, 'leadOnly': 'NEVER_MATCH'}))
    # Deliberately stable pack: changing only Git identity must still invalidate QC.
    (bin_dir / 'queue.ps1').write_text('''param($Command,$Queue,$Id,[switch]$Full,$Note)
if($Command -eq 'pack'){'stable complete fixture pack'}else{Add-Content (Join-Path $Queue 'transitions.txt') $Command}
''', encoding='utf-8')
    (bin_dir / 'piece.ps1').write_text('''param($To,$Model,$Effort,$Dir,$Files,$Check,$BriefFile,[switch]$Doc,$TimeoutMin)
function FixtureGit([string[]]$GitArguments){
 $p=[Diagnostics.Process]::new();$p.StartInfo.FileName=$env:FIXTURE_GIT
 $p.StartInfo.UseShellExecute=$false;$p.StartInfo.CreateNoWindow=$true
 $p.StartInfo.RedirectStandardOutput=$true;$p.StartInfo.RedirectStandardError=$true
 foreach($a in @('-C',$env:FIXTURE_PROJECT)+$GitArguments){$p.StartInfo.ArgumentList.Add($a)}
 $null=$p.Start();$o=$p.StandardOutput.ReadToEnd();$e=$p.StandardError.ReadToEnd();$p.WaitForExit();$rc=$p.ExitCode;$p.Dispose()
 if($rc -ne 0){throw $e}
}
Set-Content (Join-Path $Dir 'VERDICT.txt') "ACCEPT`nReviewed fixture."
switch($env:FIXTURE_MUTATION){
 'head'{FixtureGit @('commit','--allow-empty','-m','advance')}
 'branch'{FixtureGit @('checkout','-b','different-branch')}
 'index'{Set-Content (Join-Path $env:FIXTURE_PROJECT 'other.txt') 'new index';FixtureGit @('add','other.txt')}
 'record'{$record=Join-Path $env:FIXTURE_QUEUE 'done/piece.json';$job=Get-Content -Raw -LiteralPath $record|ConvertFrom-Json;$job.files=@('other.txt');$job|ConvertTo-Json|Set-Content -LiteralPath $record}
}
Push-Location $Dir
try{Invoke-Expression $Check}finally{Pop-Location}
exit 0
''', encoding='utf-8')
    p = subprocess.run([shutil.which('pwsh'), '-NoProfile', '-NonInteractive', '-File',
                        str(bin_dir / 'qc-tick.ps1'), '-Queue', str(queue)],
                       capture_output=True, text=True,
                       env={**os.environ, 'LOCALAPPDATA': str(cfg.parent),
                            'FIXTURE_PROJECT': str(project), 'FIXTURE_GIT': shutil.which('git'),
                            'FIXTURE_QUEUE': str(queue),
                            'FIXTURE_MUTATION': mutation},
                       creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0))
    assert p.returncode == 0, p.stdout + p.stderr
    receipt = queue / 'qc/piece/ACCEPTANCE.json'
    transitions = queue / 'transitions.txt'
    # Commits of other pieces move HEAD and the index during a review. The branch and the reviewed
    # files are unchanged, so the verdict stands and the receipt is bound to the identity that holds now.
    if mutation in ('none', 'non_git', 'bom', 'head', 'index'):
        assert transitions.read_text().strip() == 'accept'
        accepted = json.loads(receipt.read_text(encoding='utf-8-sig'))
        state = accepted['reviewed_git']
        assert accepted['schema_version'] == 1
        assert accepted['producer_record_sha256'] == original_record_hash
        assert Path(accepted['config']).resolve() == (cfg / 'routing.json').resolve()
        if mutation == 'non_git':
            assert state is None
            assert accepted['git_repo'] is None
            assert accepted['review_state_script'] is None
            assert accepted['review_state_sha256'] is None
        else:
            assert (state['head'] != original_head) if mutation == 'head' else (state['head'] == original_head)
            assert state['branch'] == 'main'
            assert state['files']['source.txt']['kind'] == 'file'
            assert Path(accepted['git_repo']).resolve() == project.resolve()
            assert Path(accepted['review_state_script']).resolve() == (bin_dir / 'review-state.py').resolve()
            assert accepted['review_state_sha256'] == hashlib.sha256((bin_dir / 'review-state.py').read_bytes()).hexdigest()
    else:
        assert not transitions.exists(), 'Changed Git identity cannot reuse the reviewer verdict'
        assert not receipt.exists()
        assert (queue / 'done/piece.json').exists()
