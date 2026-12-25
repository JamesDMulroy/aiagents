"""Repository ownership must exclude both queue PowerShell and Python publishers."""
import importlib.util,json,shutil,subprocess,os
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]

def run_powershell(tmp_path,body,*arguments):
 script=tmp_path/'probe.ps1';script.write_text("$ErrorActionPreference='Stop'\n. $args[0]\n"+body,encoding='utf-8')
 completed=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script),str(ROOT/'bin/repository-lease.ps1'),*map(str,arguments)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0),env={**os.environ,'GIT_CEILING_DIRECTORIES':str(tmp_path.parent)} )
 return completed

def initialize_repository(tmp_path):
 repository=tmp_path/'repo';repository.mkdir()
 completed=subprocess.run(['git','init',str(repository)],capture_output=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert completed.returncode==0,completed.stderr
 return repository

def python_lock_api():
 specification=importlib.util.spec_from_file_location('repository_fleet_lock',ROOT/'bin/fleet-lock.py')
 module=importlib.util.module_from_spec(specification);specification.loader.exec_module(module)
 return module.fleet_lock

def test_resolves_git_administrative_lock_path(tmp_path):
 repository=initialize_repository(tmp_path)
 completed=run_powershell(tmp_path,"Get-RepositoryLeasePath -Directory $args[1]",repository)
 assert completed.returncode==0,(completed.stdout,completed.stderr)
 assert Path(completed.stdout.strip()).resolve()==repository/'.git/aiagents-publication.lock'

def test_non_git_directory_is_explicitly_unpublishable(tmp_path):
 completed=run_powershell(tmp_path,"$path=Get-RepositoryLeasePath -Directory $args[1];@{isNull=($null -eq $path)}|ConvertTo-Json -Compress",tmp_path)
 assert completed.returncode==0,(completed.stdout,completed.stderr)
 assert json.loads(completed.stdout)['isNull'] is True

def test_python_holder_blocks_powershell_without_waiting(tmp_path):
 repository=initialize_repository(tmp_path);lock_path=repository/'.git/aiagents-publication.lock'
 with python_lock_api()(lock_path) as acquired:
  assert acquired
  completed=run_powershell(tmp_path,"$lease=Enter-RepositoryLease -Path $args[1];try{@{busy=($null -eq $lease)}|ConvertTo-Json -Compress}finally{if($null -ne $lease){Exit-RepositoryLease -Lease $lease}}",lock_path)
 assert completed.returncode==0,(completed.stdout,completed.stderr)
 assert json.loads(completed.stdout)['busy'] is True

def test_powershell_holder_blocks_python_until_explicit_release(tmp_path):
 repository=initialize_repository(tmp_path);lock_path=repository/'.git/aiagents-publication.lock'
 probe=tmp_path/'python-probe.py';probe.write_text("import importlib.util,json,sys\nfrom pathlib import Path\nspec=importlib.util.spec_from_file_location('lock',Path(sys.argv[1]));mod=importlib.util.module_from_spec(spec);spec.loader.exec_module(mod)\nwith mod.fleet_lock(sys.argv[2]) as acquired:print(json.dumps({'acquired':acquired}))\n")
 import sys
 body=r'''
function Probe-Python {
 $info=[Diagnostics.ProcessStartInfo]::new($args[0]);$info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
 foreach($argument in $args[1..($args.Count-1)]){$info.ArgumentList.Add($argument)}
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 try{[void]$process.Start();$output=$process.StandardOutput.ReadToEndAsync();$errors=$process.StandardError.ReadToEndAsync();$process.WaitForExit();$text=$output.GetAwaiter().GetResult();$errorText=$errors.GetAwaiter().GetResult();if($process.ExitCode -ne 0){throw $errorText};return ($text|ConvertFrom-Json).acquired}finally{$process.Dispose()}
}
$lease=Enter-RepositoryLease -Path $args[1];if($null -eq $lease){throw 'unexpected busy'}
try{$during=Probe-Python $args[2] $args[3] $args[4] $args[1]}finally{Exit-RepositoryLease -Lease $lease}
$after=Probe-Python $args[2] $args[3] $args[4] $args[1]
@{during=$during;after=$after}|ConvertTo-Json -Compress
'''
 completed=run_powershell(tmp_path,body,lock_path,sys.executable,probe,ROOT/'bin/fleet-lock.py')
 assert completed.returncode==0,(completed.stdout,completed.stderr)
 assert json.loads(completed.stdout)=={'during':False,'after':True}

def test_missing_parent_is_error_not_contention(tmp_path):
 completed=run_powershell(tmp_path,"$lease=Enter-RepositoryLease -Path $args[1];if($null -ne $lease){Exit-RepositoryLease -Lease $lease}",tmp_path/'missing/lock')
 assert completed.returncode!=0
