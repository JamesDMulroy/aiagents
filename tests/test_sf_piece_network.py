"""Actual Bash launcher network flag boundary without a model call; covers: 0.P17."""
import hashlib,json,os,shutil,subprocess,tempfile,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
@unittest.skipUnless(os.name == "posix" and shutil.which("bash"), "Linux/Bash server launcher contract")
class NetworkFlagTests(unittest.TestCase):
 def run_case(self,value):
  scratch=ROOT/'.tmp';scratch.mkdir(exist_ok=True)
  with tempfile.TemporaryDirectory(prefix='network-contract-',dir=scratch) as name:
   root=Path(name);work=root/'work';work.mkdir();helpers=root/'helpers';helpers.mkdir();brief=root/'brief.md';brief.write_text('Fixture only; no model or network.');args=root/'args.json';ledger=root/'ledger.jsonl'
   sudo=helpers/'sudo';sudo.write_text('#!/bin/sh\nexec "$@"\n');sudo.chmod(0o700)
   agent=helpers/'fixture-agent';agent.write_text('#!/usr/bin/env python3\nimport json,os,sys\nopen(os.environ["CAPTURE_ARGS"],"w").write(json.dumps(sys.argv[1:]))\n');agent.chmod(0o700)
   env=os.environ.copy();env.update(PATH=str(helpers)+os.pathsep+env['PATH'],SF_AGENT_RUN=str(agent),SF_PIECE_LEDGER=str(ledger),CAPTURE_ARGS=str(args))
   if value is None:env.pop('SF_NET',None)
   else:env['SF_NET']=value
   lock=Path('/var/lib/sf-agents/locks')/(hashlib.sha1(str(work.resolve()).encode()).hexdigest()+'.lock')
   try:
    p=subprocess.run(['bash',os.environ.get('SF_PIECE_SCRIPT',str(ROOT/'bin/sf-piece.sh')),'--to','cj','--model','luna','--dir',str(work),'--files','result.txt','--check','true','--brief-file',str(brief)],env=env,capture_output=True,text=True)
    return p,json.loads(args.read_text()) if args.exists() else None
   finally:
    if lock.exists():lock.unlink()
 def test_zero_explicitly_disables_network(self):
  p,args=self.run_case('0');self.assertEqual(p.returncode,0,p.stderr);self.assertIn('sandbox_workspace_write.network_access=false',args);self.assertNotIn('sandbox_workspace_write.network_access=true',args)
 def test_unset_explicitly_disables_network(self):
  p,args=self.run_case(None);self.assertEqual(p.returncode,0,p.stderr);self.assertIn('sandbox_workspace_write.network_access=false',args)
 def test_empty_explicitly_disables_network(self):
  p,args=self.run_case('');self.assertEqual(p.returncode,0,p.stderr);self.assertIn('sandbox_workspace_write.network_access=false',args)
 def test_one_explicitly_enables_network(self):
  p,args=self.run_case('1');self.assertEqual(p.returncode,0,p.stderr);self.assertIn('sandbox_workspace_write.network_access=true',args)
 def test_invalid_value_refuses_before_agent_launch(self):
  p,args=self.run_case('false');self.assertEqual(p.returncode,2,p.stderr);self.assertIsNone(args)
if __name__=='__main__':unittest.main()
