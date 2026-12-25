"""Follow-up processes retain production logs and all diagnostics through hidden launcher; covers0.P17."""
import json,os,shutil,subprocess,sys
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]

def invoke(tmp_path,executable,args):
 request=tmp_path/'request.json';log=tmp_path/'attempt.log';log.write_text('production evidence\n')
 request.write_text(json.dumps({'source':str(ROOT/'bin/queue.ps1'),'exe':executable,'args':args,'dir':str(tmp_path),'log':str(log)}))
 script=tmp_path/'probe.ps1';script.write_text("$ErrorActionPreference='Stop';$r=[IO.File]::ReadAllText($args[0])|ConvertFrom-Json;$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($r.source,[ref]$tokens,[ref]$errors);$fn=$ast.Find({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Invoke-QueueGateProcess'},$true);$probe=Join-Path $PSScriptRoot 'definitions.ps1';$fn.Extent.Text|Set-Content -LiteralPath $probe;foreach($helper in 'owned-command.ps1','owned-command.py','hidden-worker.pyw'){Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $r.source) $helper) -Destination $PSScriptRoot -Force};. $probe;try{$rc=Invoke-QueueGateProcess -Arguments $r.args -Directory $r.dir -Log $r.log -Executable $r.exe -Append;Write-Output ('RC='+$rc)}catch{Write-Output ('ERROR='+$_.Exception.Message);exit 17}",encoding='utf-8')
 p=subprocess.run([shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script),str(request)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0));return p,log

def test_append_retains_production_and_full_output(tmp_path):
 p,log=invoke(tmp_path,sys.executable,['-c','import sys;print("child stdout");print("child stderr",file=sys.stderr);sys.exit(7)'])
 assert p.returncode==0 and 'RC=7' in p.stdout,(p.stdout,p.stderr)
 text=log.read_text();assert text.startswith('production evidence\n') and 'child stdout' in text and 'child stderr' in text
 assert not list(tmp_path.glob('*.stderr'))

def test_failed_start_preserves_prior_log_and_reports_error(tmp_path):
 p,log=invoke(tmp_path,str(tmp_path/'missing.exe'),[])
 assert p.returncode==17 and 'ERROR=' in p.stdout and log.read_text()=='production evidence\n'
 assert not list(tmp_path.glob('*.stderr'))
