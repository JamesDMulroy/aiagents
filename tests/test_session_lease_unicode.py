"""Reject encoding aliases before acquiring session leases; covers 0.P19."""
import subprocess
from test_session_lease import pwsh,load_prefix,encoded_command

def test_unpaired_surrogates_cannot_alias_replacement_character(pwsh):
 source=load_prefix()+r'''
foreach($bad in @([string][char]0xD800,[string][char]0xDC00)) {
 foreach($pair in @(@($bad,'sid'),@('account',$bad))) {
  $rejected=$false
  try {$m=Enter-SessionLease -Account $pair[0] -SessionId $pair[1];if($m){Exit-SessionLease $m}}
  catch {$rejected=$true}
  if(-not $rejected){throw 'ill-formed UTF16 accepted as a replacement alias'}
 }
}
$m=Enter-SessionLease -Account ([string][char]0xFFFD) -SessionId 'valid-replacement'
if(-not $m){throw 'valid replacement character unexpectedly rejected'}
Exit-SessionLease $m
'REJECTED-ALIASES'
'''
 p=subprocess.run([pwsh,'-NoProfile','-NonInteractive','-EncodedCommand',encoded_command(source)],capture_output=True,text=True,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 assert p.returncode==0,p.stderr
 assert p.stdout.strip()=='REJECTED-ALIASES'
