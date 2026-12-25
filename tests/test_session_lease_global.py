"""Lease must also cover independent Windows logon sessions; covers 0.P19."""
import hashlib,subprocess
from test_session_lease import pwsh,start_holder,wait_for_receipt,stop_owned_child,load_prefix,encoded_command,ps_quote,run_once

def test_lease_is_visible_in_machine_global_namespace(pwsh,tmp_path):
 account='cross-session-account';sid='cross-session-id';name='Global\\QuotaSessionLease_'+hashlib.sha256((account+'\0'+sid).encode()).hexdigest().upper()
 owner=start_holder(pwsh,account,sid,tmp_path/'global.receipt')
 try:
  wait_for_receipt(owner,tmp_path/'global.receipt','ACQUIRED')
  source="$ErrorActionPreference='Stop';$m=[Threading.Mutex]::OpenExisting("+ps_quote(name)+");try{if($m.WaitOne(0)){ $m.ReleaseMutex();throw 'lease was not owned' };'GLOBAL-BUSY'}finally{$m.Dispose()}"
  p=subprocess.run([pwsh,'-NoProfile','-NonInteractive','-EncodedCommand',encoded_command(source)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
  assert p.returncode==0,p.stderr
  assert p.stdout.strip()=='GLOBAL-BUSY'
 finally:stop_owned_child(owner)

def test_nul_delimited_key_components_cannot_alias(pwsh):
 source=load_prefix()+"$bad='left'+[char]0+'right';foreach($pair in @(@($bad,'sid'),@('account',$bad))){$rejected=$false;try{$m=Enter-SessionLease -Account $pair[0] -SessionId $pair[1];if($m){Exit-SessionLease $m}}catch{$rejected=$true};if(-not $rejected){throw 'NUL component accepted'}};'REJECTED'"
 p=subprocess.run([pwsh,'-NoProfile','-NonInteractive','-EncodedCommand',encoded_command(source)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert p.returncode==0,p.stderr
 assert p.stdout.strip()=='REJECTED'
