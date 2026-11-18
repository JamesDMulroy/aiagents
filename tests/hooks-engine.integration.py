"""Read-only lifecycle regression: loopback response fixture, no model request.
Run through the approved hidden launcher. Args: quota home name, evidence JSON path.
"""
import subprocess, os, json, threading, queue, time, pathlib, sys, shutil
# The native codex.exe: $AIAGENTS_CODEX_EXE, the npm package's vendored binary, or PATH.
_pkg = pathlib.Path(os.environ.get('APPDATA', '')) / 'npm/node_modules/@openai/codex/node_modules/@openai'
exe = os.environ.get('AIAGENTS_CODEX_EXE') or next((str(p) for p in _pkg.glob('codex-win32-*/vendor/*/bin/codex.exe')), None) or shutil.which('codex.exe')
if not exe: raise SystemExit('SKIP: codex.exe not found')
from http.server import HTTPServer,BaseHTTPRequestHandler
class Handler(BaseHTTPRequestHandler):
 def log_message(self,*args):pass
 def do_GET(self):
  self.send_response(200);self.send_header('Content-Type','application/json');self.end_headers();self.wfile.write(b'{"data":[],"models":[]}')
 def do_POST(self):
  self.rfile.read(int(self.headers.get('Content-Length','0')))
  self.send_response(200);self.send_header('Content-Type','text/event-stream');self.end_headers()
  msg={'id':'msg_probe','type':'message','role':'assistant','status':'completed','content':[{'type':'output_text','text':'Hook fixture completed.'}]}
  events=[{'type':'response.created','response':{'id':'resp_probe'}},{'type':'response.output_item.done','output_index':0,'item':msg},{'type':'response.completed','response':{'id':'resp_probe','status':'completed','output':[msg],'usage':{'input_tokens':1,'output_tokens':1,'total_tokens':2}}}]
  for e in events:self.wfile.write(('event: '+e['type']+'\ndata: '+json.dumps(e)+'\n\n').encode())
server=HTTPServer(('127.0.0.1',0),Handler);threading.Thread(target=server.serve_forever,daemon=True).start()
env=os.environ.copy();env['CODEX_HOME']=str(pathlib.Path.home()/(sys.argv[1] if len(sys.argv)>1 else '.codex'))
env['AIAGENTS_INSTANCE']='hook-fixture';env['AIAGENTS_OWNER_PID']='0'
p=subprocess.Popen([exe,'-c','skills.bundled.enabled=false','--dangerously-bypass-hook-trust','-c','model_provider="hook_probe"','-c','model_providers.hook_probe={name="Hook probe",base_url="http://127.0.0.1:'+str(server.server_port)+'/v1",wire_api="responses",request_max_retries=0,stream_max_retries=0}','app-server'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,env=env,creationflags=subprocess.CREATE_NO_WINDOW)
q=queue.Queue(); errors=[]; records=[]
def read():
 for line in p.stdout: q.put(json.loads(line))
def err():
 for line in p.stderr: errors.append(line)
threading.Thread(target=read,daemon=True).start();threading.Thread(target=err,daemon=True).start()
def call(i,method,params):
 p.stdin.write(json.dumps({'id':i,'method':method,'params':params})+'\n');p.stdin.flush()
 deadline=time.monotonic()+30
 while time.monotonic()<deadline:
  try: m=q.get(timeout=1)
  except queue.Empty: continue
  records.append(m)
  if m.get('id')==i: return m
 raise RuntimeError('RPC response timeout '+method)
try:
 print(json.dumps(call(1,'initialize',{'clientInfo':{'name':'hook-diagnostic','version':'1'},'capabilities':{'experimentalApi':True}})))
 p.stdin.write('{"method":"initialized"}\n');p.stdin.flush()
 listed=call(2,'hooks/list',{'cwd':str(pathlib.Path.home())})
 print('HOOKS',len(listed.get('result',{}).get('data',[])))
 hooks=[h for group in listed['result']['data'] for h in group['hooks']]
 expected=sum(h['eventName'] in ('sessionStart','userPromptSubmit','stop') for h in hooks)
 assert expected>=5, 'Missing lifecycle hooks'
 assert all(h['enabled'] and h['trustStatus']=='trusted' for h in hooks), 'Hook disabled or untrusted'
 result=call(3,'thread/start',{'cwd':str(pathlib.Path.home()),'ephemeral':True,'approvalPolicy':'never','sandbox':'danger-full-access'})
 print('THREAD',result['result']['thread']['id'])
 print('TURN',json.dumps(call(4,'turn/start',{'threadId':result['result']['thread']['id'],'input':[{'type':'text','text':'Local lifecycle hook diagnostic; no autonomous work.'}]})))
 end=time.monotonic()+60
 completed=False
 while time.monotonic()<end:
  try:
   event=q.get(timeout=1);records.append(event)
   if event.get('method')=='turn/completed':
    completed=True;break
  except queue.Empty: pass
 assert completed, 'Lifecycle diagnostic did not complete within test timeout'
 runs=[m['params']['run'] for m in records if m.get('method')=='hook/completed']
 assert len(runs)==expected and all(r['status']=='completed' and not r['entries'] for r in runs), runs
 assert not errors, errors
 print('PASS:',len(runs),'real lifecycle hook completions')
finally:
 p.stdin.close()
 try:p.wait(timeout=10)
 except subprocess.TimeoutExpired:p.kill();p.wait()
 server.shutdown();server.server_close()
 (pathlib.Path(sys.argv[2]) if len(sys.argv)>2 else pathlib.Path(__file__).parent.parent/'.tmp'/'hooks-engine-results.json').write_text(json.dumps({'messages':records,'stderr':errors},indent=2),encoding='utf-8')
 for m in records:
  if 'hook' in m.get('method','').lower(): print('EVENT',json.dumps(m))
 print('STDERR',''.join(errors))
