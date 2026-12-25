import json, pathlib, subprocess, tempfile, unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
ROUTE=ROOT/'bin/stage-route.ps1'
GOOD={'worker':'worker-a','model':'model-a','effort':'steady'}
SECOND={'worker':'worker-b','model':'model-b','effort':'deep'}
def config(rows):return {'stageRoutes':{'production':{'code':rows,'default':[SECOND]}}}
def invoke(data,*args):
    with tempfile.TemporaryDirectory() as d:
        p=pathlib.Path(d)/'routes.json';p.write_text(data if isinstance(data,str) else json.dumps(data))
        return subprocess.run(['pwsh','-NoProfile','-NonInteractive','-File',str(ROUTE),'-Stage','production','-ConfigPath',str(p),*args],capture_output=True,text=True,timeout=20)
class TestSchema(unittest.TestCase):
    def test_controls(self):
        r=invoke(config([GOOD,SECOND]),'-Kind','code','-Out','WORKER-A');self.assertEqual(r.returncode,0);self.assertEqual(json.loads(r.stdout),{'stage':'production','kind':'code',**SECOND,'rank':2})
        r=invoke(config([GOOD]),'-Kind','other');self.assertEqual(r.returncode,0);self.assertEqual(json.loads(r.stdout)['worker'],'worker-b')
        r=invoke(config([GOOD]),'-Kind','code','-Not','worker-a');self.assertEqual(r.returncode,3);self.assertTrue(r.stdout.startswith('no worker left'))
    def test_malformed_json_has_safe_diagnostic(self):
        r=invoke('{"stageRoutes": {"synthetic-sentinel":', '-Kind','code');self.assertEqual(r.returncode,2);self.assertNotIn('synthetic-sentinel',r.stdout+r.stderr);self.assertFalse(r.stderr.strip())
    def test_malformed_fields_never_select_or_skip(self):
        for key,val in [('worker',None),('worker',False),('model',{}),('effort',[]),('effort',' '),('model','')]:
            with self.subTest(key=key,val=val):
                r=invoke(config([{**GOOD,key:val},SECOND]),'-Kind','code','-Out','worker-a');self.assertEqual(r.returncode,2);self.assertEqual(r.stdout.strip(),'bad route');self.assertFalse(r.stderr.strip())
if __name__=='__main__':unittest.main()
