"""Slot receipts identify a process lifetime, not only a reusable PID."""
import json,os,pathlib,shutil,subprocess,uuid
ROOT=pathlib.Path(__file__).resolve().parents[1]
def emit(tmp_path,name):
    root=tmp_path/name;root.mkdir();(root/'slots').mkdir()
    script=root/'emit.ps1';script.write_text("""$ErrorActionPreference='Stop'
$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($env:QUEUE_SOURCE,[ref]$tokens,[ref]$errors)
foreach($name in @('Write-SlotFile','Quote-PowerShellLiteral','Set-SlotState')){$f=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name},$true);if(-not $f){throw "missing function $name"};Invoke-Expression $f.Extent.Text}
$script:QueueScriptPath=$env:QUEUE_SOURCE
$Q=$PSScriptRoot
Set-SlotState 'a' 'running' 'first'
$first=[IO.File]::ReadAllText((Join-Path $Q 'slots/a.json'))
$firstObject=$first|ConvertFrom-Json
& ([scriptblock]::Create($firstObject.stopCommand))|Out-Null
$stopValue=[IO.File]::ReadAllText((Join-Path $Q 'slots/a.stop'))
Set-SlotState 'a' 'idle' $null
$second=[IO.File]::ReadAllText((Join-Path $Q 'slots/a.json'))
@{first=$first;second=$second;stopValue=$stopValue;expectedStart=(Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')}|ConvertTo-Json -Depth 5|Set-Content (Join-Path $Q 'result.json')
""")
    p=subprocess.run([shutil.which('pwsh.exe') or shutil.which('pwsh'),'-NoProfile','-NonInteractive','-File',str(script)],capture_output=True,text=True,env=dict(os.environ,QUEUE_SOURCE=str(ROOT/'bin/queue.ps1')),creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    assert p.returncode==0,p.stdout+p.stderr
    result=json.loads((root/'result.json').read_text(encoding='utf-8-sig'))
    result['first']=json.loads(result['first']);result['second']=json.loads(result['second'])
    return result
def test_slot_identity_stays_stable_for_process_lifetime(tmp_path):
    result=emit(tmp_path,"queue's place");a,b=result['first'],result['second']
    assert a['processStartedUtc']==b['processStartedUtc']==result['expectedStart']
    assert a['launchToken']==b['launchToken'];uuid.UUID(a['launchToken'])
    assert a["purpose"] == "queue worker" and a["owner"]
    assert "queue.ps1" in a["stopCommand"] and " stop " in a["stopCommand"]
    assert "queue''s place" in a["stopCommand"]
    assert result['stopValue'].strip() == 'stop'
    assert a['piece']=='first' and b['state']=='idle' and a['pid']==b['pid']
def test_distinct_processes_have_distinct_launch_tokens(tmp_path):
    a=emit(tmp_path,'one')['first'];b=emit(tmp_path,'two')['first']
    assert a['launchToken']!=b['launchToken']
    assert a['processStartedUtc']!=b['processStartedUtc']
