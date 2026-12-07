"""Queue pack must run git through the hidden Invoke-QueueGit helper; covers 0.P17."""
import re,shutil,subprocess
from pathlib import Path
import pytest
ROOT=Path(__file__).resolve().parents[1]
QUEUE=ROOT/'bin'/'queue.ps1'
NOWIN=getattr(subprocess,'CREATE_NO_WINDOW',0)
PWSH=shutil.which('pwsh')
EXTRACT="$ErrorActionPreference='Stop';$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($args[0],[ref]$tokens,[ref]$errors);$fn=$ast.Find({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Invoke-QueueGit'},$true);if(-not $fn){Write-Output 'MISSING';exit 3};Invoke-Expression $fn.Extent.Text;"

def function_text():
 text=QUEUE.read_text(encoding='utf-8')
 m=re.search(r'^function Invoke-QueueGit\b',text,re.M)
 assert m,'function Invoke-QueueGit missing'
 start=m.start();depth=0;seen=False
 for i in range(text.index('{',start),len(text)):
  c=text[i]
  if c=='{':depth+=1;seen=True
  elif c=='}':
   depth-=1
   if seen and depth==0:return text[start:i+1]
 raise AssertionError('unterminated Invoke-QueueGit')

def test_no_native_git_call_operator():
 text=QUEUE.read_text(encoding='utf-8')
 assert 'function Invoke-QueueGit' in text
 assert not re.search(r'(^|[\s(=;{])&\s+git\b',text,re.M)

def test_helper_is_hidden_process():
 body=function_text()
 assert 'ProcessStartInfo' in body
 assert 'CreateNoWindow = $true' in body
 assert 'UseShellExecute = $false' in body

def run_ps(tmp_path,call):
 script=tmp_path/'probe.ps1';script.write_text(EXTRACT+call,encoding='utf-8')
 return subprocess.run([PWSH,'-NoProfile','-NonInteractive','-File',str(script),str(QUEUE)],capture_output=True,text=True,creationflags=NOWIN)

@pytest.mark.skipif(PWSH is None,reason='pwsh not available')
def test_helper_returns_stdout_and_never_throws(tmp_path):
 repo=tmp_path/'repo';repo.mkdir()
 def git(*a):subprocess.run(['git','-C',str(repo),*a],check=True,capture_output=True,creationflags=NOWIN)
 git('init');(repo/'a.txt').write_text('a\n');git('add','a.txt')
 git('-c','user.name=t','-c','user.email=t@example.com','commit','-m','first subject')
 call=f"$o=Invoke-QueueGit -Directory '{repo}' -Arguments @('log','-1','--format=%s');Write-Output ('OUT='+(@($o) -join '|'));$b=Invoke-QueueGit -Directory '{repo}' -Arguments @('status','--bogus');Write-Output 'DONE'"
 p=run_ps(tmp_path,call)
 assert p.returncode==0,(p.stdout,p.stderr)
 assert 'OUT=first subject' in p.stdout and 'DONE' in p.stdout,(p.stdout,p.stderr)
